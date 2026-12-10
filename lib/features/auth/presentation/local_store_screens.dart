import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../../../core/persistence/pos_database.dart';
import '../../../core/security/offline_pin.dart';
import '../../../theme/app_theme.dart';

enum LocalStoreSetupResult { created, restored }

class LocalStoreSetupScreen extends StatefulWidget {
  const LocalStoreSetupScreen({
    this.database,
    this.checkRestoreAvailability = true,
    super.key,
  });

  final PosDatabase? database;
  final bool checkRestoreAvailability;

  @override
  State<LocalStoreSetupScreen> createState() => _LocalStoreSetupScreenState();
}

class _LocalStoreSetupScreenState extends State<LocalStoreSetupScreen> {
  final _formKey = GlobalKey<FormState>();
  final _storeName = TextEditingController();
  final _ownerName = TextEditingController();
  final _pin = TextEditingController();
  final _confirmPin = TextEditingController();
  final _productName = TextEditingController();
  final _price = TextEditingController();
  final _stock = TextEditingController(text: '0');
  bool _busy = false;
  bool _canRestoreBackup = false;
  String? _error;

  @override
  void dispose() {
    _storeName.dispose();
    _ownerName.dispose();
    _pin.dispose();
    _confirmPin.dispose();
    _productName.dispose();
    _price.dispose();
    _stock.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    if (widget.checkRestoreAvailability) {
      _checkRestoreAvailability();
    } else {
      _canRestoreBackup = true;
    }
  }

  Future<void> _checkRestoreAvailability() async {
    try {
      final database = widget.database;
      if (database == null) {
        if (!mounted) return;
        setState(() => _canRestoreBackup = true);
        return;
      }
      final canRestore = await database.isFreshInstall();
      if (!mounted) return;
      setState(() => _canRestoreBackup = canRestore);
    } catch (error) {
      if (!mounted) return;
      setState(
        () => _error = 'Could not check backup restore availability: $error',
      );
    }
  }

  Future<void> _createStore() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final random = Random.secure();
    final salt = List<int>.generate(
      16,
      (_) => random.nextInt(256),
    ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
    final storeUuid = const Uuid().v4();
    final storeName = _storeName.text.trim();
    final ownerName = _ownerName.text.trim();
    final price = double.parse(_price.text);
    final stock = double.parse(_stock.text);
    try {
      final database = widget.database;
      if (database == null) {
        throw StateError('Local database is unavailable.');
      }
      if (!await database.isFreshInstall()) {
        throw StateError(
          'This device already contains store data. Sign in to that store before setting up a standalone store.',
        );
      }
      await database.hydrate(
        {
          'tenant': {
            'id': 1,
            'uuid': storeUuid,
            'name': storeName,
            'slug': 'local-${storeUuid.substring(0, 8)}',
            'status': 'active',
            'store_archetype': 'retail',
          },
          'entitlements': {
            'enabled_modules': ['retail'],
          },
          'receipt_settings': {
            'store_name': storeName,
            'store_mode': 'retail',
            'receipt_paper_width': '58mm',
            'receipt_footer_note': 'Thank you for supporting local!',
          },
          'store_settings': {
            'allow_negative_stock': false,
            'require_pin_for_line_void': true,
            'vat_registered': false,
            'vat_rate': 12.0,
          },
          'categories': [
            {
              'id': 1,
              'client_uuid': const Uuid().v4(),
              'name': 'General',
              'slug': 'general',
              'sort_order': 0,
            },
          ],
          'products': [
            {
              'id': 1,
              'client_uuid': const Uuid().v4(),
              'category_id': 1,
              'name': _productName.text.trim(),
              'sku': null,
              'barcode': null,
              'stock_qty': stock,
              'selling_price': price,
              'track_inventory': true,
              'tax_category': 'standard',
              'cost_price': 0,
              'low_stock_threshold': 0,
              'allows_decimal_quantity': false,
              'unit_name': 'unit',
            },
          ],
          'staff': [
            {
              'id': 1,
              'client_uuid': const Uuid().v4(),
              'name': ownerName,
              'role': 'owner',
              'is_active': true,
              'offline_verifier': {
                'salt': salt,
                'hash': pinVerifier(salt, _pin.text),
              },
            },
          ],
          'loyalty_program': null,
          'loyalty_customers': <Map<String, dynamic>>[],
          'business_day': null,
          'current_shift': null,
          'latest_z_reading': null,
        },
        localProfile: {
          'store_uuid': storeUuid,
          'store_name': storeName,
          'owner_name': ownerName,
          'mode': 'standalone',
          'created_at': DateTime.now().toUtc().toIso8601String(),
        },
      );
      if (!mounted) return;
      Navigator.of(context).pop(LocalStoreSetupResult.created);
    } catch (error) {
      if (!context.mounted) return;
      setState(() {
        _error = 'Local store setup failed: $error';
        _busy = false;
      });
    }
  }

  Future<void> _restoreFromBackup() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final database = widget.database;
      if (database == null) {
        throw StateError('Local database is unavailable.');
      }
      if (!await database.isFreshInstall()) {
        if (!mounted) return;
        setState(() => _canRestoreBackup = false);
        throw StateError(
          'Restore is available only when this device has no existing store data.',
        );
      }

      final selection = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['db'],
      );
      if (!mounted || selection == null) return;
      if (selection.files.isEmpty) {
        throw StateError('No backup file was selected.');
      }
      final picked = selection.files.single;
      final backupPath = picked.path;
      if (backupPath == null || backupPath.isEmpty) {
        throw StateError('The selected backup file could not be accessed.');
      }

      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Restore standalone backup?'),
          content: Text(
            'Restore "${picked.name}" to this device? The backup will be validated before it is imported.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Restore'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;

      await database.restoreStandaloneBackup(backupPath);
      if (!mounted) return;
      Navigator.of(context).pop(LocalStoreSetupResult.restored);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = 'Backup restore failed: $error');
    } finally {
      if (mounted && _busy) setState(() => _busy = false);
    }
  }

  String? _required(String? value, String label) =>
      value == null || value.trim().isEmpty ? '$label is required.' : null;

  String? _validAmount(String? value, String label) {
    final amount = double.tryParse(value ?? '');
    return amount != null && amount.isFinite && amount >= 0
        ? null
        : 'Enter a valid $label.';
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Set up standalone store')),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Form(
            key: _formKey,
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Text(
                  'Your store works offline',
                  style: Theme.of(context).textTheme.headlineSmall
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Store details, a manager PIN, and your first product are saved on this device. No account or internet is required.',
                  style: TextStyle(color: AppColors.inkSecondary),
                ),
                const SizedBox(height: 20),
                TextFormField(
                  controller: _storeName,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(labelText: 'Store name'),
                  validator: (value) => _required(value, 'Store name'),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _ownerName,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                    labelText: 'Owner / manager name',
                  ),
                  validator: (value) => _required(value, 'Owner name'),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _pin,
                  obscureText: true,
                  keyboardType: TextInputType.number,
                  maxLength: 6,
                  decoration: const InputDecoration(
                    labelText: 'Manager PIN (4–6 digits)',
                    counterText: '',
                  ),
                  validator: (value) =>
                      value != null && RegExp(r'^\d{4,6}$').hasMatch(value)
                      ? null
                      : 'Enter a 4–6 digit PIN.',
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _confirmPin,
                  obscureText: true,
                  keyboardType: TextInputType.number,
                  maxLength: 6,
                  decoration: const InputDecoration(
                    labelText: 'Confirm manager PIN',
                    counterText: '',
                  ),
                  validator: (value) =>
                      value == _pin.text ? null : 'PINs do not match.',
                ),
                const SizedBox(height: 18),
                Text(
                  'First product',
                  style: Theme.of(context).textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: _productName,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(labelText: 'Product name'),
                  validator: (value) => _required(value, 'Product name'),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextFormField(
                        controller: _price,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'Selling price',
                          prefixText: '₱ ',
                        ),
                        validator: (value) => _validAmount(value, 'price'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextFormField(
                        controller: _stock,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'Opening stock',
                        ),
                        validator: (value) => _validAmount(value, 'quantity'),
                      ),
                    ),
                  ],
                ),
                if (_error != null) ...[
                  const SizedBox(height: 14),
                  Text(
                    _error!,
                    style: const TextStyle(color: AppColors.danger),
                  ),
                ],
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: _busy ? null : _createStore,
                  style: FilledButton.styleFrom(minimumSize: const Size(0, 52)),
                  child: _busy
                      ? const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Create local store'),
                ),
                if (_canRestoreBackup) ...[
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    key: const ValueKey('restore-standalone-backup'),
                    onPressed: _busy ? null : _restoreFromBackup,
                    icon: const Icon(Icons.settings_backup_restore),
                    label: const Text(
                      'Already have a backup? Restore from Backup (.db)',
                    ),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 52),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class LocalStoreUnlockScreen extends StatefulWidget {
  const LocalStoreUnlockScreen({
    required this.database,
    required this.storeName,
    required this.onUnlocked,
    super.key,
  });

  final PosDatabase database;
  final String storeName;
  final VoidCallback onUnlocked;

  @override
  State<LocalStoreUnlockScreen> createState() => _LocalStoreUnlockScreenState();
}

class _LocalStoreUnlockScreenState extends State<LocalStoreUnlockScreen> {
  final _pin = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _pin.dispose();
    super.dispose();
  }

  Future<void> _unlock() async {
    if (!RegExp(r'^\d{4,6}$').hasMatch(_pin.text)) {
      setState(() => _error = 'Enter a 4–6 digit PIN.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final remaining = await widget.database.localPinLockRemaining();
      if (remaining != null) {
        if (!context.mounted) return;
        setState(() {
          _busy = false;
          _error =
              'Too many attempts. Try again in ${remaining.inSeconds + 1} seconds.';
        });
        return;
      }
      final staff = await widget.database.staff();
      final accepted = staff.any((member) {
        final verifier = member['offline_verifier'];
        return member['is_active'] != false &&
            verifier is Map &&
            verifier['salt'] is String &&
            verifier['hash'] is String &&
            verifyOfflinePin(
              pin: _pin.text,
              salt: verifier['salt'] as String,
              expectedHash: verifier['hash'] as String,
            );
      });
      if (!context.mounted) return;
      if (!accepted) {
        await widget.database.recordLocalPinFailure();
        if (!context.mounted) return;
        final lockRemaining = await widget.database.localPinLockRemaining();
        if (!context.mounted) return;
        setState(() {
          _busy = false;
          _error = lockRemaining == null
              ? 'PIN not recognized.'
              : 'Too many attempts. Try again in ${lockRemaining.inSeconds + 1} seconds.';
        });
        return;
      }
      await widget.database.clearLocalPinFailures();
      if (!context.mounted) return;
      FocusManager.instance.primaryFocus?.unfocus();
      widget.onUnlocked();
    } catch (error) {
      if (!context.mounted) return;
      setState(() {
        _busy = false;
        _error = 'Could not unlock local store: $error';
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: max(0, constraints.maxHeight - 48),
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Align(
                          child: Container(
                            width: 72,
                            height: 72,
                            decoration: BoxDecoration(
                              color: Theme.of(context).colorScheme.primary
                                  .withValues(alpha: 0.10),
                              borderRadius: BorderRadius.circular(
                                AppRadius.card,
                              ),
                            ),
                            child: Icon(
                              Icons.storefront,
                              size: 40,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          widget.storeName,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.headlineSmall
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          'Enter the local manager PIN to continue.',
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 20),
                        TextField(
                          controller: _pin,
                          obscureText: true,
                          keyboardType: TextInputType.number,
                          maxLength: 6,
                          onSubmitted: (_) => _unlock(),
                          decoration: const InputDecoration(
                            labelText: 'Manager PIN',
                            counterText: '',
                            prefixIcon: Icon(Icons.lock_outline),
                          ),
                        ),
                        const SizedBox(height: 12),
                        if (_error != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: Text(
                              _error!,
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: AppColors.danger),
                            ),
                          ),
                        FilledButton(
                          onPressed: _busy ? null : _unlock,
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, 52),
                          ),
                          child: _busy
                              ? const SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Text('Unlock register'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
