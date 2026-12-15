import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:path/path.dart' as path;
import 'package:share_plus/share_plus.dart';
import 'package:uuid/uuid.dart';

import 'csv_import_preview_dialog.dart';
import '../core/csv/pos_csv_service.dart';
import '../core/printing/pos_printer_transport.dart';
import '../core/persistence/pos_database.dart';
import '../core/security/offline_pin.dart';
import '../core/licensing/offline_license_verifier.dart';
import '../core/licensing/cloud_entitlements.dart';
import '../core/licensing/store_entitlements.dart';
import '../core/media/pos_image_codec.dart';
import '../core/models/mobile_permissions.dart';
import '../core/network/mobile_api.dart';
import '../features/operations/presentation/pin_pad_dialog.dart';
import '../features/printing/presentation/thermal_print_button.dart';
import '../shared/presentation/pos_page_header.dart';
import '../shared/presentation/pos_record_list.dart';
import '../theme/app_theme.dart';

enum LocalBackofficeSection {
  products,
  categories,
  stockIn,
  drawer,
  staff,
  settings,
  backup,
  reports,
}

enum LocalBackofficeSettingsArea {
  posSecurity,
  store,
  taxReceipt,
  printerDevice,
  backupRestore,
}

class LocalBackofficeScreen extends StatefulWidget {
  const LocalBackofficeScreen({
    required this.database,
    required this.printController,
    required this.authorizedBy,
    required this.standalone,
    required this.online,
    required this.userRole,
    required this.storeName,
    required this.onSaveWorkspaceSettings,
    required this.onThemeChanged,
    this.permissions = const {},
    this.api,
    this.onRefreshCloudBootstrap,
    this.onOpenAdminPortal,
    this.onAdjustLoyaltyPoints,
    this.initialSection = LocalBackofficeSection.products,
    this.initialSettingsArea,
    this.embedded = false,
    this.onSectionChanged,
    this.settingsUnlocked = false,
    this.onLockSettings,
    this.onUnlockSettings,
    super.key,
  });

  final PosDatabase database;
  final PosPrintController printController;
  final Map<String, dynamic> authorizedBy;
  final bool standalone;
  final bool online;
  final String userRole;
  final String storeName;
  final Map<String, dynamic> permissions;
  final PosRemoteDataSource? api;
  final Future<void> Function()? onRefreshCloudBootstrap;
  final Future<void> Function(Map<String, dynamic> settings)
  onSaveWorkspaceSettings;
  final ValueChanged<String> onThemeChanged;
  final Future<void> Function()? onOpenAdminPortal;
  final Future<bool> Function(Map<String, dynamic> adjustment)?
  onAdjustLoyaltyPoints;
  final LocalBackofficeSection initialSection;
  final LocalBackofficeSettingsArea? initialSettingsArea;
  final bool embedded;
  final ValueChanged<LocalBackofficeSection>? onSectionChanged;
  final bool settingsUnlocked;
  final VoidCallback? onLockSettings;
  final VoidCallback? onUnlockSettings;

  @override
  State<LocalBackofficeScreen> createState() => _LocalBackofficeScreenState();
}

class _LocalBackofficeScreenState extends State<LocalBackofficeScreen> {
  static const _sections = LocalBackofficeSection.values;
  static const _labels = [
    'Products',
    'Categories',
    'Stock-In & Adjustments',
    'Cash Drawer Ledger',
    'Staff & PINs',
    'Store & Receipt Settings',
    'Backup & Restore',
    'Reports & CSV Export',
  ];
  static const _icons = [
    Icons.inventory_2_outlined,
    Icons.category_outlined,
    Icons.add_box_outlined,
    Icons.account_balance_wallet_outlined,
    Icons.people_outline,
    Icons.settings_outlined,
    Icons.backup_outlined,
    Icons.file_download_outlined,
  ];

  List<LocalBackofficeSection> get _visibleSections => widget.standalone
      ? _sections
      : _sections
            .where((section) => section != LocalBackofficeSection.backup)
            .toList();

  late LocalBackofficeSection _section;
  List<Map<String, dynamic>> _products = [];
  List<Map<String, dynamic>> _categories = [];
  List<Map<String, dynamic>> _staff = [];
  List<Map<String, dynamic>> _cloudStores = [];
  List<Map<String, dynamic>> _movements = [];
  List<Map<String, dynamic>> _drawerMovements = [];
  Map<String, dynamic> _storeSettings = const {};
  Map<String, dynamic> _receiptSettings = const {};
  Map<String, dynamic>? _localProfile;
  String? _lastBackupAt;
  String _search = '';
  String? _movementType;
  int? _movementProductId;
  int? _productCategoryFilter;
  bool? _productActiveFilter;
  bool _loading = true;
  bool _hasLoaded = false;
  bool _working = false;
  bool _isPro = false;
  bool _online = false;
  DateTimeRange? _salesDateRange;
  late LocalBackofficeSettingsArea _settingsArea;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;

  PosDatabase get _db => widget.database;
  PosCsvService get _csv => PosCsvService(_db);
  MobileBackofficePermissions get _capabilities =>
      MobileBackofficePermissions.fromMap(widget.permissions);
  bool get _canManageCatalog =>
      widget.standalone || _capabilities.canManageCatalog;
  bool get _canAdjustStock => widget.standalone || _capabilities.canAdjustStock;
  bool get _canManageStaff => widget.standalone || _capabilities.canManageStaff;
  bool get _canManageSettings => const {
    'tenant_admin',
    'owner',
    'manager',
  }.contains(widget.userRole.toLowerCase());
  bool get _canManageStoreSettings =>
      widget.standalone ||
      const {'tenant_admin', 'owner'}.contains(widget.userRole.toLowerCase());

  List<LocalBackofficeSettingsArea> get _visibleSettingsAreas => [
    if (_canManageSettings) LocalBackofficeSettingsArea.posSecurity,
    if (_canManageSettings && _canManageStoreSettings) ...[
      LocalBackofficeSettingsArea.store,
      LocalBackofficeSettingsArea.taxReceipt,
    ],
    if (_canManageSettings) LocalBackofficeSettingsArea.printerDevice,
    if (_canManageSettings && widget.standalone)
      LocalBackofficeSettingsArea.backupRestore,
  ];

  @override
  void initState() {
    super.initState();
    _section =
        !widget.standalone &&
            widget.initialSection == LocalBackofficeSection.backup
        ? LocalBackofficeSection.products
        : widget.initialSection;
    _settingsArea =
        widget.initialSettingsArea ?? LocalBackofficeSettingsArea.posSecurity;
    _online = widget.online;
    if (!widget.standalone) {
      _connectivitySubscription = Connectivity().onConnectivityChanged.listen(
        (results) {
          if (!mounted) return;
          final wasOnline = _online;
          final isOnline = results.any(
            (result) => result != ConnectivityResult.none,
          );
          setState(() => _online = isOnline);
          if (!wasOnline && isOnline && _canManageStaff) _load();
        },
        onError: (Object error) {
          if (!mounted) return;
          setState(() => _online = false);
          _notify('Connectivity check failed; workspace saves are disabled.');
        },
      );
      _checkConnectivity();
    }
    if (widget.embedded &&
        _section == LocalBackofficeSection.settings &&
        !widget.settingsUnlocked) {
      _loading = false;
    } else {
      _load();
    }
  }

  @override
  void didUpdateWidget(covariant LocalBackofficeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialSection != widget.initialSection) {
      _section =
          !widget.standalone &&
              widget.initialSection == LocalBackofficeSection.backup
          ? LocalBackofficeSection.products
          : widget.initialSection;
    }
    if (oldWidget.initialSettingsArea != widget.initialSettingsArea &&
        widget.initialSettingsArea != null) {
      _settingsArea = widget.initialSettingsArea!;
    }
    if (_visibleSettingsAreas.isNotEmpty &&
        !_visibleSettingsAreas.contains(_settingsArea)) {
      _settingsArea = _visibleSettingsAreas.first;
    }
    if (widget.embedded &&
        widget.initialSection == LocalBackofficeSection.settings &&
        widget.settingsUnlocked &&
        !oldWidget.settingsUnlocked &&
        !_hasLoaded &&
        !_loading) {
      _loading = true;
      _load();
    }
  }

  Future<void> _checkConnectivity() async {
    try {
      final results = await Connectivity().checkConnectivity();
      if (!mounted) return;
      final wasOnline = _online;
      final isOnline = results.any(
        (result) => result != ConnectivityResult.none,
      );
      setState(() => _online = isOnline);
      if (!wasOnline && isOnline && _canManageStaff) _load();
    } catch (error) {
      if (!mounted) return;
      setState(() => _online = false);
      _notify('Connectivity check failed; workspace saves are disabled.');
    }
  }

  @override
  void dispose() {
    _connectivitySubscription?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (widget.embedded &&
        _section == LocalBackofficeSection.settings &&
        !widget.settingsUnlocked) {
      return;
    }
    try {
      final values = await Future.wait([
        _db.products(),
        _db.categories(),
        _db.staff(),
        _db.storeSettings(),
        _db.appData('receipt_settings'),
        _db.localStoreProfile(),
        _db.stockMovements(),
        _db.appData('last_backup_at'),
        _db.db.query('drawer_movements', orderBy: 'id DESC'),
      ]);
      final entitlements = await _db.currentEntitlements();
      final cloudEntitlements = await _db.cloudEntitlements();
      final standalone = await _db.isStandaloneMode();
      var staff = values[2] as List<Map<String, dynamic>>;
      var stores = <Map<String, dynamic>>[];
      if (!widget.standalone &&
          _online &&
          _canManageStaff &&
          widget.api != null) {
        final cloudStaff = await widget.api!.staff();
        final remoteMembers = cloudStaff['staff'];
        final remoteStores = cloudStaff['stores'];
        final cachedById = {
          for (final member in staff) '${member['id']}': member,
        };
        if (remoteMembers is List) {
          staff = remoteMembers.whereType<Map>().map((value) {
            final member = Map<String, dynamic>.from(value);
            final cached = cachedById['${member['id']}'];
            return {...?cached, ...member};
          }).toList();
        }
        if (remoteStores is List) {
          stores = remoteStores
              .whereType<Map>()
              .map((value) => Map<String, dynamic>.from(value))
              .toList();
        }
      }
      if (!mounted) return;
      setState(() {
        _products = values[0] as List<Map<String, dynamic>>;
        _categories = values[1] as List<Map<String, dynamic>>;
        _staff = staff;
        _cloudStores = stores;
        _storeSettings = values[3] as Map<String, dynamic>? ?? const {};
        _receiptSettings = values[4] as Map<String, dynamic>? ?? const {};
        _localProfile = values[5] as Map<String, dynamic>?;
        _movements = values[6] as List<Map<String, dynamic>>;
        _lastBackupAt = (values[7] as Map<String, dynamic>?)?['value']
            ?.toString();
        _drawerMovements = (values[8] as List)
            .map((row) => Map<String, dynamic>.from(row as Map))
            .toList();
        _isPro = standalone ? entitlements.isPro : cloudEntitlements.isPremium;
        _loading = false;
        _hasLoaded = true;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _hasLoaded = true;
      });
      _notify('Could not load local backoffice data: $error');
    }
  }

  void _notify(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Widget _backofficeNotice(bool allowed) {
    if (widget.standalone) return const SizedBox.shrink();
    final title = !allowed
        ? 'Managed by Owner/Admin'
        : !_online
        ? 'Internet connection required'
        : 'Cloud backoffice changes enabled';
    final detail = !allowed
        ? 'This section is read-only for your account. Ask the Owner/Admin to make changes.'
        : !_online
        ? 'Internet connection required for Cloud backoffice changes.'
        : 'Changes are saved on the server and the local POS data refreshes after confirmation.';
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: ListTile(
        leading: Icon(
          !allowed
              ? Icons.admin_panel_settings_outlined
              : !_online
              ? Icons.cloud_off_outlined
              : Icons.cloud_sync_outlined,
        ),
        title: Text(title),
        subtitle: Text(detail),
      ),
    );
  }

  Future<bool> _cloudWriteIsOnline() async {
    if (!_online) {
      _notify('Internet connection required for Cloud backoffice changes.');
      return false;
    }
    try {
      final connectivity = await Connectivity().checkConnectivity();
      if (connectivity.every((result) => result == ConnectivityResult.none)) {
        if (mounted) setState(() => _online = false);
        _notify('Internet connection required for Cloud backoffice changes.');
        return false;
      }
      return true;
    } on PlatformException catch (error) {
      if (mounted) setState(() => _online = false);
      _notify('Connectivity check failed; Cloud changes were not sent: $error');
      return false;
    }
  }

  Future<void> _runCloudMutation({
    required bool allowed,
    required Future<void> Function(PosRemoteDataSource api) mutation,
    required String successMessage,
    required String failureMessage,
  }) async {
    if (!allowed) {
      _notify('Managed by Owner/Admin.');
      return;
    }
    if (!await _cloudWriteIsOnline()) return;
    final api = widget.api;
    final refresh = widget.onRefreshCloudBootstrap;
    if (api == null || refresh == null) {
      _notify('Cloud backoffice API is unavailable; no changes were sent.');
      return;
    }

    setState(() => _working = true);
    var serverAccepted = false;
    try {
      await mutation(api);
      serverAccepted = true;
      try {
        await refresh();
      } catch (error) {
        _notify('Cloud change saved, but local data refresh failed: $error');
        return;
      }
      await _load();
      if (mounted) _notify(successMessage);
    } on DioException catch (error) {
      final description = _cloudErrorDescription(error);
      _notify(
        serverAccepted
            ? 'Cloud change saved, but local data refresh failed: $description'
            : '$failureMessage: $description',
      );
    } catch (error) {
      _notify(
        serverAccepted
            ? 'Cloud change saved, but local data refresh failed: $error'
            : '$failureMessage: $error',
      );
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  String _cloudErrorDescription(DioException error) {
    final response = error.response?.data;
    if (response is Map) {
      final errors = response['errors'];
      if (errors is Map) {
        for (final value in errors.values) {
          if (value is List && value.isNotEmpty) return '${value.first}';
        }
      }
      final message = response['message'];
      if (message is String && message.isNotEmpty) return message;
    }
    return error.message ?? error.toString();
  }

  int? _integer(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse('$value');
  }

  Future<void> _editCategory([Map<String, dynamic>? category]) async {
    if (!_canManageCatalog) {
      _notify('Managed by Owner/Admin.');
      return;
    }
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _CategoryEditorDialog(category: category),
    );
    if (!mounted || result == null) return;
    if (!widget.standalone) {
      final categoryId = _integer(category?['id']);
      await _runCloudMutation(
        allowed: _canManageCatalog,
        mutation: (api) async {
          if (categoryId == null) {
            await api.createCategory(result);
          } else {
            await api.updateCategory(categoryId, result);
          }
        },
        successMessage: categoryId == null
            ? 'Category created.'
            : 'Category updated.',
        failureMessage: 'Category could not be saved',
      );
      return;
    }
    try {
      await _db.saveCategory({...?category, ...result});
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      _notify(category == null ? 'Category created.' : 'Category updated.');
    } catch (error) {
      if (!mounted) return;
      _notify('Category could not be saved: $error');
    }
  }

  Future<void> _deleteCategory(Map<String, dynamic> category) async {
    final confirmed = await _confirm(
      'Delete category?',
      'Products must be reassigned or deactivated before this category can be deleted.',
    );
    if (!mounted || !confirmed) return;
    if (!widget.standalone) {
      final categoryId = _integer(category['id']);
      if (categoryId == null) {
        _notify('Category could not be deleted: invalid category ID.');
        return;
      }
      await _runCloudMutation(
        allowed: _canManageCatalog,
        mutation: (api) async {
          await api.deleteCategory(categoryId);
        },
        successMessage: 'Category archived.',
        failureMessage: 'Category could not be deleted',
      );
      return;
    }
    try {
      await _db.deleteCategory(category['id'] as int);
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      _notify('Category deleted.');
    } catch (error) {
      if (!mounted) return;
      _notify('$error');
    }
  }

  Future<void> _editProduct([Map<String, dynamic>? product]) async {
    if (!_canManageCatalog) {
      _notify('Managed by Owner/Admin.');
      return;
    }
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _ProductEditorDialog(
        product: product,
        categories: _categories,
        scanBarcode: _scanBarcode,
        canEditImages: widget.standalone,
        canEditVariants: widget.standalone,
        canScanBarcode:
            widget.standalone &&
            !kIsWeb &&
            (Platform.isAndroid || Platform.isIOS),
        canCaptureImage:
            widget.standalone &&
            !kIsWeb &&
            (Platform.isAndroid || Platform.isIOS),
      ),
    );
    if (!mounted || result == null) return;
    if (!widget.standalone) {
      final productId = _integer(product?['id']);
      await _runCloudMutation(
        allowed: _canManageCatalog,
        mutation: (api) async {
          if (productId == null) {
            await api.createProduct(result);
          } else {
            await api.updateProduct(productId, result);
          }
        },
        successMessage: productId == null
            ? 'Product created.'
            : 'Product updated.',
        failureMessage: 'Product could not be saved',
      );
      return;
    }
    try {
      final imageChanged = result.remove('_product_image_changed') == true;
      final imageBytes = result.remove('_product_image_bytes') as Uint8List?;
      final savedProduct = await _db.saveProduct(
        result,
        performedBy: widget.authorizedBy,
      );
      if (imageChanged) {
        try {
          await _db.saveProductImage(
            productId: savedProduct['id'] as int,
            bytes: imageBytes,
          );
        } catch (error) {
          if (!mounted) return;
          await _load();
          if (!mounted) return;
          _notify('Product saved, but its image could not be saved: $error');
          return;
        }
      }
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      _notify(product == null ? 'Product created.' : 'Product updated.');
    } catch (error) {
      if (!mounted) return;
      _notify('Product could not be saved: $error');
    }
  }

  Future<void> _deleteProduct(Map<String, dynamic> product) async {
    final confirmed = await _confirm(
      'Archive product?',
      'This product will no longer be active in the catalog.',
    );
    if (!mounted || !confirmed) return;
    final productId = _integer(product['id']);
    if (productId == null) {
      _notify('Product could not be archived: invalid product ID.');
      return;
    }
    if (widget.standalone) {
      _notify('Product archiving is available in Cloud Mode only.');
      return;
    }
    await _runCloudMutation(
      allowed: _canManageCatalog,
      mutation: (api) async {
        await api.deleteProduct(productId);
      },
      successMessage: 'Product archived.',
      failureMessage: 'Product could not be archived',
    );
  }

  Future<void> _selectProductImage(Map<String, dynamic> product) async {
    try {
      final selection = await FilePicker.platform.pickFiles(
        type: FileType.image,
        withData: true,
      );
      if (!mounted || selection == null) return;
      final bytes = selection.files.single.bytes;
      if (bytes == null) {
        throw StateError('The selected image could not be read.');
      }
      await _db.saveProductImage(productId: product['id'] as int, bytes: bytes);
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      _notify('Product thumbnail saved.');
    } catch (error) {
      if (!mounted) return;
      _notify('Product thumbnail could not be saved: $error');
    }
  }

  Future<void> _clearProductImage(Map<String, dynamic> product) async {
    try {
      await _db.saveProductImage(productId: product['id'] as int);
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      _notify('Product thumbnail cleared.');
    } catch (error) {
      if (!mounted) return;
      _notify('Product thumbnail could not be cleared: $error');
    }
  }

  Future<String?> _scanBarcode() async {
    if (kIsWeb || !(Platform.isAndroid || Platform.isIOS)) return null;
    final barcode = await showDialog<String>(
      context: context,
      builder: (dialogContext) => Dialog(
        child: SizedBox(
          height: 420,
          child: Column(
            children: [
              AppBar(
                title: const Text('Scan barcode'),
                automaticallyImplyLeading: false,
                actions: [
                  IconButton(
                    onPressed: () => Navigator.pop(dialogContext),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              Expanded(
                child: MobileScanner(
                  onDetect: (capture) {
                    final value = capture.barcodes.firstOrNull?.rawValue;
                    if (value != null && dialogContext.mounted) {
                      Navigator.pop(dialogContext, value);
                    }
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted) return null;
    return barcode;
  }

  Future<void> _editStaff([Map<String, dynamic>? member]) async {
    if (!_canManageStaff) {
      _notify('Managed by Owner/Admin.');
      return;
    }
    if (!widget.standalone) {
      final result = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (_) =>
            _CloudStaffEditorDialog(member: member, stores: _cloudStores),
      );
      if (!mounted || result == null) return;
      final userId = _integer(member?['id']);
      await _runCloudMutation(
        allowed: _canManageStaff,
        mutation: (api) async {
          if (userId == null) {
            await api.createStaff(result);
          } else {
            await api.updateStaff(userId, result);
          }
        },
        successMessage: userId == null
            ? 'Staff member added.'
            : 'Staff member updated.',
        failureMessage: 'Staff change rejected',
      );
      return;
    }
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _StaffEditorDialog(member: member),
    );
    if (!mounted || result == null) return;
    final input = Map<String, dynamic>.from(result);
    final pin = input.remove('pin') as String?;
    try {
      await _db.saveStaff(input, pin: pin);
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      _notify(member == null ? 'Staff member added.' : 'Staff member updated.');
    } catch (error) {
      if (!mounted) return;
      _notify('Staff change rejected: $error');
    }
  }

  Future<void> _addStockMovement() async {
    if (!_canAdjustStock) {
      _notify('Managed by Owner/Admin.');
      return;
    }
    final trackedProducts = _products
        .where((product) => product['track_inventory'] == true)
        .toList();
    if (trackedProducts.isEmpty) {
      _notify('Create or enable inventory tracking for a product first.');
      return;
    }
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _StockMovementDialog(
        products: trackedProducts,
        initialProductId: _movementProductId,
        initialMovementType: _movementType,
        cloudMode: !widget.standalone,
      ),
    );
    if (!mounted || result == null) return;
    if (!widget.standalone) {
      final movementType = switch (result['movement_type']) {
        'adjustment_add' => 'adjustment',
        'adjustment_sub' => 'adjustment',
        'damage_loss' => 'damage',
        final value => '$value',
      };
      final direction = switch (result['movement_type']) {
        'adjustment_add' => 'in',
        'adjustment_sub' => 'out',
        _ => null,
      };
      await _runCloudMutation(
        allowed: _canAdjustStock,
        mutation: (api) async {
          await api.adjustInventory({
            'product_id': result['product_id'],
            'type': movementType,
            'quantity': result['quantity'],
            'direction': direction,
            'reason': result['reason'],
            if ('${result['batch_number'] ?? ''}'.trim().isNotEmpty)
              'batch_number': result['batch_number'],
            if ('${result['expiry_date'] ?? ''}'.trim().isNotEmpty)
              'expiry_date': result['expiry_date'],
          });
          if (mounted) {
            setState(() {
              _movementProductId = result['product_id'] as int;
              _movementType = result['movement_type'] as String;
            });
          }
        },
        successMessage: 'Stock movement recorded.',
        failureMessage: 'Stock movement failed',
      );
      return;
    }
    try {
      await _db.adjustStock(
        productId: result['product_id'] as int,
        movementType: result['movement_type'] as String,
        quantity: result['quantity'] as double,
        unitCost: result['unit_cost'] as double?,
        batchNumber: result['batch_number'] as String?,
        expiryDate: result['expiry_date'] as String?,
        reason: result['reason'] as String?,
        performedBy: widget.authorizedBy,
      );
      if (!mounted) return;
      setState(() {
        _movementProductId = result['product_id'] as int;
        _movementType = result['movement_type'] as String;
      });
      await _load();
      if (!mounted) return;
      _notify('Stock movement recorded.');
    } catch (error) {
      if (!mounted) return;
      _notify('Stock movement failed: $error');
    }
  }

  Future<bool> _confirm(String title, String message) async =>
      await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Continue'),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _exportBackup() async {
    if (_working) return;
    setState(() => _working = true);
    try {
      if (!kIsWeb && Platform.isWindows) {
        final destinationPath = await FilePicker.platform.saveFile(
          dialogTitle: 'Save CA-POS database backup',
          fileName: _backupFileName(),
          type: FileType.custom,
          allowedExtensions: const ['db'],
        );
        if (!mounted || destinationPath == null) return;
        final targetPath = path.extension(destinationPath).isEmpty
            ? '$destinationPath.db'
            : destinationPath;
        final file = await _db.exportBackup(destinationPath: targetPath);
        if (!mounted) return;
        final backedUpAt = (await _db.appData('last_backup_at'))?['value'];
        if (!mounted) return;
        setState(() => _lastBackupAt = backedUpAt?.toString());
        _notify('Local backup saved to ${file.path}');
        return;
      }

      final file = await _db.exportBackup();
      if (!mounted) return;
      final backedUpAt = (await _db.appData('last_backup_at'))?['value'];
      if (!mounted) return;
      setState(() => _lastBackupAt = backedUpAt?.toString());
      await SharePlus.instance.share(
        ShareParams(
          title: 'CA-POS local database backup',
          text: 'Keep this file in a secure location. It contains store data.',
          files: [XFile(file.path)],
        ),
      );
    } catch (error) {
      if (!mounted) return;
      _notify('Backup could not be exported: $error');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  String _backupFileName() {
    final now = DateTime.now();
    String twoDigits(int value) => value.toString().padLeft(2, '0');
    return 'ca_pos_backup_${now.year}${twoDigits(now.month)}'
        '${twoDigits(now.day)}_${twoDigits(now.hour)}'
        '${twoDigits(now.minute)}${twoDigits(now.second)}.db';
  }

  Future<void> _exportInventoryCsv() async {
    if (_working) return;
    setState(() => _working = true);
    try {
      final csv = await _csv.exportInventoryCsv();
      if (!mounted) return;
      final destination = await _csv.deliverCsv('ca_pos_inventory.csv', csv);
      if (!mounted || destination == null) return;
      _notify(
        destination == 'shared'
            ? 'Inventory CSV shared.'
            : 'Inventory CSV saved to $destination',
      );
    } catch (error) {
      if (!mounted) return;
      _notify('Inventory CSV could not be exported: $error');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _exportSalesCsv() async {
    if (_working) return;
    final today = DateTime.now();
    final selectedRange = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: DateTime(today.year + 1),
      initialDateRange:
          _salesDateRange ??
          DateTimeRange(
            start: DateTime(today.year, today.month, today.day),
            end: DateTime(today.year, today.month, today.day),
          ),
      helpText: 'Select sale date range',
    );
    if (!mounted || selectedRange == null) return;
    setState(() {
      _salesDateRange = selectedRange;
      _working = true;
    });
    try {
      final csv = await _csv.exportSalesCsv(
        startDate: selectedRange.start,
        endDate: selectedRange.end,
      );
      if (!mounted) return;
      final destination = await _csv.deliverCsv('ca_pos_sales.csv', csv);
      if (!mounted || destination == null) return;
      _notify(
        destination == 'shared'
            ? 'Sales CSV shared.'
            : 'Sales CSV saved to $destination',
      );
    } catch (error) {
      if (!mounted) return;
      _notify('Sales CSV could not be exported: $error');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _shareCsvTemplate() async {
    try {
      final destination = await _csv.deliverCsv(
        'ca_pos_products_template.csv',
        PosCsvService.productTemplate,
      );
      if (!mounted || destination == null) return;
      _notify(
        destination == 'shared'
            ? 'CSV template shared.'
            : 'CSV template saved to $destination',
      );
    } catch (error) {
      if (!mounted) return;
      _notify('CSV template could not be created: $error');
    }
  }

  Future<void> _importProductsCsv() async {
    if (_working) return;
    final selection = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['csv'],
      withData: true,
    );
    if (!mounted || selection == null) return;
    try {
      final file = selection.files.single;
      final bytes =
          file.bytes ??
          (!kIsWeb && file.path != null
              ? await File(file.path!).readAsBytes()
              : null);
      if (bytes == null) {
        _notify('The selected CSV file could not be read.');
        return;
      }
      final csv = utf8.decode(bytes);
      if (!mounted) return;
      final importedCount = await showDialog<int>(
        context: context,
        barrierDismissible: false,
        builder: (_) => CsvImportPreviewDialog(
          csv: csv,
          service: _csv,
          performedBy: widget.authorizedBy,
        ),
      );
      if (!mounted || importedCount == null) return;
      await _load();
      if (!mounted) return;
      _notify('Imported $importedCount product(s).');
    } on FormatException catch (error) {
      if (!mounted) return;
      _notify('CSV could not be parsed: ${error.message}');
    } catch (error) {
      if (!mounted) return;
      _notify('Products could not be imported: $error');
    }
  }

  Future<Map<String, dynamic>?> _verifyOwnerPin() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final pin = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PinPadDialog(title: 'Owner PIN required'),
    );
    if (!mounted || pin == null) return null;
    final staff = await _db.staff();
    if (!mounted) return null;
    for (final member in staff) {
      final role = member['role'];
      final verifier = member['offline_verifier'];
      final isOwner = role == 'owner' || role == 'tenant_admin';
      if (isOwner &&
          member['is_active'] != false &&
          verifier is Map &&
          verifier['salt'] is String &&
          verifier['hash'] is String &&
          verifyOfflinePin(
            pin: pin,
            salt: verifier['salt'] as String,
            expectedHash: verifier['hash'] as String,
          )) {
        return member;
      }
    }
    _notify('Active Owner PIN not recognized.');
    return null;
  }

  Future<Map<String, dynamic>?> _verifyPointsManagerPin() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final pin = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PinPadDialog(title: 'Owner / Manager PIN required'),
    );
    if (!mounted || pin == null) return null;
    final staff = await _db.staff();
    if (!mounted) return null;
    for (final member in staff) {
      final role = '${member['role'] ?? ''}'.toLowerCase();
      final verifier = member['offline_verifier'];
      if ((role == 'owner' || role == 'tenant_admin' || role == 'manager') &&
          member['is_active'] != false &&
          verifier is Map &&
          verifier['salt'] is String &&
          verifier['hash'] is String &&
          verifyOfflinePin(
            pin: pin,
            salt: verifier['salt'] as String,
            expectedHash: verifier['hash'] as String,
          )) {
        return member;
      }
    }
    _notify('Active Owner / Manager PIN not recognized.');
    return null;
  }

  Future<void> _adjustLoyaltyPoints() async {
    final authorizer = await _verifyPointsManagerPin();
    if (!mounted || authorizer == null) return;
    final customers = await _db.pointsCustomers();
    if (!mounted) return;
    if (customers.isEmpty) {
      _notify('Add a points member before recording an adjustment.');
      return;
    }
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _PointsAdjustmentDialog(customers: customers),
    );
    if (!mounted || result == null) return;
    try {
      final callback = widget.onAdjustLoyaltyPoints;
      if (callback == null) {
        _notify('Requires internet connection');
        return;
      }
      final adjusted = await callback({
        ...result,
        'adjustment_id': const Uuid().v4(),
        'authorized_by': authorizer,
      });
      if (!mounted || !adjusted) return;
      _notify('Points adjustment recorded.');
    } catch (error) {
      if (!mounted) return;
      _notify('Points adjustment failed: $error');
    }
  }

  Future<void> _restoreBackup() async {
    if (_working) return;
    final owner = await _verifyOwnerPin();
    if (!mounted || owner == null) return;
    final confirmed = await _confirm(
      'Replace local store data?',
      'Restoring overwrites this device’s current database. Continue only if you have verified the selected backup.',
    );
    if (!mounted || !confirmed) return;
    final selection = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['db'],
    );
    if (!mounted || selection == null) return;
    final sourcePath = selection.files.single.path;
    if (sourcePath == null) {
      _notify('The selected backup file is not accessible.');
      return;
    }
    setState(() => _working = true);
    try {
      await _db.restoreBackup(sourcePath);
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      _notify('Backup restored. POS data has been reloaded.');
    } catch (error) {
      if (!mounted) return;
      _notify('Backup restore was rejected: $error');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Widget _sectionBody() => switch (_section) {
    LocalBackofficeSection.products => _productsSection(),
    LocalBackofficeSection.categories => _categoriesSection(),
    LocalBackofficeSection.stockIn => _stockSection(),
    LocalBackofficeSection.drawer => _drawerSection(),
    LocalBackofficeSection.staff => _staffSection(),
    LocalBackofficeSection.settings => _settingsSection(),
    LocalBackofficeSection.backup => _backupSection(),
    LocalBackofficeSection.reports => _reportsSection(),
  };

  String _settingsAreaLabel(LocalBackofficeSettingsArea area) => switch (area) {
    LocalBackofficeSettingsArea.posSecurity => 'POS & Security',
    LocalBackofficeSettingsArea.store => 'Store',
    LocalBackofficeSettingsArea.taxReceipt => 'Tax & Receipt',
    LocalBackofficeSettingsArea.printerDevice => 'Printer & Device',
    LocalBackofficeSettingsArea.backupRestore => 'Backup & Restore',
  };

  Widget _settingsLockedView() => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 480),
      child: Card(
        margin: const EdgeInsets.all(24),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.lock_outline,
                size: 40,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(height: 12),
              Text(
                'Settings Locked',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 8),
              const Text(
                'Verify an Owner or Manager PIN to access the permitted Settings sections.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 18),
              FilledButton.icon(
                onPressed: widget.onUnlockSettings,
                icon: const Icon(Icons.lock_open),
                label: const Text('Unlock Settings'),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _settingsWorkspace() {
    if (_visibleSettingsAreas.isEmpty) {
      return const Center(
        child: Text('Settings are unavailable for this role.'),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: PosPageHeader(
            icon: Icons.settings_outlined,
            title: 'Settings',
            subtitle: 'Configure store and device behavior.',
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Chip(
                avatar: Icon(Icons.lock_open, size: 18),
                label: Text('Unlocked · auto-lock in 5 min'),
              ),
              OutlinedButton.icon(
                onPressed: widget.onLockSettings,
                icon: const Icon(Icons.lock_outline),
                label: const Text('Lock Settings'),
              ),
              if (widget.onOpenAdminPortal != null)
                TextButton.icon(
                  onPressed: widget.onOpenAdminPortal,
                  icon: const Icon(Icons.open_in_browser_outlined),
                  label: const Text('Web Admin Portal'),
                ),
            ],
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              for (final area in _visibleSettingsAreas)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: ChoiceChip(
                    label: Text(_settingsAreaLabel(area)),
                    selected: _settingsArea == area,
                    onSelected: (selected) {
                      if (selected) setState(() => _settingsArea = area);
                    },
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: switch (_settingsArea) {
              LocalBackofficeSettingsArea.posSecurity ||
              LocalBackofficeSettingsArea.store ||
              LocalBackofficeSettingsArea.taxReceipt ||
              LocalBackofficeSettingsArea.printerDevice => _settingsSection(),
              LocalBackofficeSettingsArea.backupRestore => _backupSection(),
            },
          ),
        ),
      ],
    );
  }

  Widget _sectionHeading({
    required String description,
    required VoidCallback? onAdd,
    required String addLabel,
  }) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
    child: Row(
      children: [
        Expanded(
          child: Text(
            description,
            style: const TextStyle(color: AppColors.inkSecondary),
          ),
        ),
        FilledButton.icon(
          onPressed: _working || onAdd == null ? null : onAdd,
          icon: const Icon(Icons.add),
          label: Text(addLabel),
        ),
      ],
    ),
  );

  Widget _productsSection() {
    final query = _search.trim().toLowerCase();
    final products = _products.where((product) {
      if (_productCategoryFilter != null &&
          product['category_id'] != _productCategoryFilter) {
        return false;
      }
      if (_productActiveFilter != null &&
          (product['is_active'] != false) != _productActiveFilter) {
        return false;
      }
      if (query.isEmpty) return true;
      return [
        product['name'],
        product['sku'],
        product['barcode'],
      ].any((value) => '$value'.toLowerCase().contains(query));
    }).toList();
    return Column(
      children: [
        _backofficeNotice(_canManageCatalog),
        _sectionHeading(
          description: widget.standalone
              ? 'Manage products, prices, tax categories, and variants.'
              : 'Browse products, prices, tax categories, and variants.',
          onAdd: _canManageCatalog && (widget.standalone || _online)
              ? () => _editProduct()
              : null,
          addLabel: 'Add product',
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: _working ? null : _shareCsvTemplate,
                  icon: const Icon(Icons.description_outlined),
                  label: const Text('CSV Template'),
                ),
                OutlinedButton.icon(
                  onPressed: _working || !widget.standalone
                      ? null
                      : _importProductsCsv,
                  icon: const Icon(Icons.upload_file_outlined),
                  label: const Text('Import Products (CSV)'),
                ),
                OutlinedButton.icon(
                  onPressed: _working ? null : _exportInventoryCsv,
                  icon: const Icon(Icons.download_outlined),
                  label: const Text('Export Inventory CSV'),
                ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            children: [
              TextField(
                onChanged: (value) => setState(() => _search = value),
                decoration: const InputDecoration(
                  hintText: 'Search name, SKU, or barcode',
                  prefixIcon: Icon(Icons.search),
                ),
              ),
              Wrap(
                spacing: 12,
                children: [
                  DropdownButton<int?>(
                    value: _productCategoryFilter,
                    hint: const Text('All categories'),
                    items: [
                      const DropdownMenuItem<int?>(
                        value: null,
                        child: Text('All categories'),
                      ),
                      for (final category in _categories)
                        DropdownMenuItem<int?>(
                          value: category['id'] as int,
                          child: Text('${category['name']}'),
                        ),
                    ],
                    onChanged: (value) =>
                        setState(() => _productCategoryFilter = value),
                  ),
                  DropdownButton<bool?>(
                    value: _productActiveFilter,
                    hint: const Text('All statuses'),
                    items: const [
                      DropdownMenuItem<bool?>(
                        value: null,
                        child: Text('All statuses'),
                      ),
                      DropdownMenuItem(value: true, child: Text('Active')),
                      DropdownMenuItem(value: false, child: Text('Inactive')),
                    ],
                    onChanged: (value) =>
                        setState(() => _productActiveFilter = value),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: PosRecordList(
            itemCount: products.length,
            emptyLabel: 'No matching products.',
            itemBuilder: (context, index) {
              final product = products[index];
              final category = _categories.where(
                (item) => item['id'] == product['category_id'],
              );
              final categoryName = category.isEmpty
                  ? 'Uncategorized'
                  : '${category.first['name']}';
              final active = product['is_active'] != false;
              final identifiers = [
                if ('${product['sku'] ?? ''}'.trim().isNotEmpty)
                  'SKU ${product['sku']}',
                if ('${product['barcode'] ?? ''}'.trim().isNotEmpty)
                  'Barcode ${product['barcode']}',
              ];
              final stock = _number(product['stock_qty']);
              final semantic =
                  Theme.of(context).extension<PosSemanticColors>() ??
                  PosSemanticColors.locked;
              final outOfStock =
                  product['track_inventory'] == true && stock <= 0;
              final lowStock =
                  product['track_inventory'] == true &&
                  !outOfStock &&
                  stock <= _number(product['reorder_level']);
              final primary = Theme.of(context).colorScheme.primary;
              return ListTile(
                leading: CircleAvatar(
                  backgroundColor: active
                      ? primary.withValues(alpha: 0.10)
                      : AppColors.surfaceSubtle,
                  child: product['image_blob'] is Uint8List
                      ? ClipOval(
                          child: Image.memory(
                            product['image_blob'] as Uint8List,
                            width: 40,
                            height: 40,
                            fit: BoxFit.cover,
                            errorBuilder: (_, _, _) => Icon(
                              Icons.inventory_2_outlined,
                              color: active ? primary : AppColors.inkMuted,
                            ),
                          ),
                        )
                      : Icon(
                          Icons.inventory_2_outlined,
                          color: active ? primary : AppColors.inkMuted,
                        ),
                ),
                title: Text('${product['name']}'),
                subtitle: Text(
                  '$categoryName · ${identifiers.isEmpty ? 'No SKU/barcode' : identifiers.join(' · ')} · Stock ${stock.toStringAsFixed(2)}',
                ),
                trailing: SizedBox(
                  width: 116,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        '₱${_money(product['selling_price'])}',
                        style: AppTextStyles.price,
                      ),
                      Text(
                        active ? 'Active' : 'Inactive',
                        style: TextStyle(
                          color: active
                              ? semantic.positive
                              : AppColors.inkMuted,
                          fontSize: 12,
                        ),
                      ),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: outOfStock
                              ? AppColors.dangerSoft
                              : lowStock
                              ? AppColors.warningSoft
                              : AppColors.surfaceSubtle,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          child: Text(
                            outOfStock
                                ? 'Out of stock'
                                : lowStock
                                ? 'Low stock · ${stock.toStringAsFixed(2)}'
                                : 'Stock ${stock.toStringAsFixed(2)}',
                            style: TextStyle(
                              fontSize: 10,
                              color: outOfStock
                                  ? semantic.danger
                                  : lowStock
                                  ? semantic.warning
                                  : AppColors.inkSecondary,
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Change product thumbnail',
                        visualDensity: VisualDensity.compact,
                        onPressed: widget.standalone
                            ? () => _selectProductImage(product)
                            : null,
                        icon: const Icon(Icons.image_outlined, size: 18),
                      ),
                      if (product['image_blob'] != null)
                        IconButton(
                          tooltip: 'Clear product thumbnail',
                          visualDensity: VisualDensity.compact,
                          onPressed: widget.standalone
                              ? () => _clearProductImage(product)
                              : null,
                          icon: const Icon(Icons.hide_image_outlined, size: 18),
                        ),
                      if (!widget.standalone && _canManageCatalog)
                        PopupMenuButton<String>(
                          tooltip: 'Product actions',
                          onSelected: (action) {
                            if (action == 'edit') {
                              _editProduct(product);
                            } else if (action == 'delete') {
                              _deleteProduct(product);
                            }
                          },
                          itemBuilder: (_) => [
                            PopupMenuItem(
                              enabled: _online,
                              value: 'edit',
                              child: Text('Edit'),
                            ),
                            PopupMenuItem(
                              enabled: _online,
                              value: 'delete',
                              child: Text('Archive'),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
                onTap: _canManageCatalog && (widget.standalone || _online)
                    ? () => _editProduct(product)
                    : null,
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _profitReportCard() => FutureBuilder<Map<String, dynamic>>(
    future: _isPro
        ? _db.estimatedProfitSummary(
            startDate: _salesDateRange?.start,
            endDate: _salesDateRange?.end,
          )
        : Future.value(const <String, dynamic>{}),
    builder: (context, snapshot) {
      if (!_isPro) {
        return Card(
          child: ListTile(
            title: Text(
              widget.standalone
                  ? 'Estimated gross profit · CA-POS Pro'
                  : 'Estimated gross profit · Local Device Receipts Only',
            ),
            subtitle: Text(
              widget.standalone
                  ? 'Upgrade to view historical Ginansya reports.'
                  : 'Premium reporting uses receipts stored on this device only; this is not tenant-wide Cloud analytics.',
            ),
            trailing: Chip(label: Text(widget.standalone ? 'Pro' : 'Premium')),
          ),
        );
      }
      if (snapshot.hasError) {
        return Card(
          child: ListTile(
            title: Text(_profitReportTitle),
            subtitle: Text('Report could not be loaded: ${snapshot.error}'),
          ),
        );
      }
      final report = snapshot.data;
      if (report == null) {
        return Card(
          child: ListTile(
            title: Text(_profitReportTitle),
            subtitle: LinearProgressIndicator(),
          ),
        );
      }
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _profitReportTitle,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (!widget.standalone) ...[
                const SizedBox(height: 4),
                const Text(
                  'Cloud mode · Local Device Receipts Only. This is not tenant-wide Cloud analytics.',
                ),
              ],
              const SizedBox(height: 8),
              Text(
                '₱${_money(_number(report['estimated_profit_centavos']) / 100)}',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              Text(
                'Costed revenue ₱${_money(_number(report['tracked_cost_net_revenue_centavos']) / 100)} · COGS ₱${_money(_number(report['cogs_centavos']) / 100)}',
              ),
              Text(
                'Uncosted revenue ₱${_money(_number(report['uncosted_revenue_centavos']) / 100)} across ${report['uncosted_line_count']} lines. Profit excludes those lines.',
              ),
            ],
          ),
        ),
      );
    },
  );

  String get _profitReportTitle => widget.standalone
      ? 'Estimated gross profit'
      : 'Estimated gross profit · Local Device Receipts Only';

  Widget _lowStockReportCard() => FutureBuilder<List<Map<String, dynamic>>>(
    future: _isPro
        ? _db.lowStockProducts()
        : Future.value(const <Map<String, dynamic>>[]),
    builder: (context, snapshot) {
      if (!_isPro) {
        return Card(
          child: ListTile(
            title: Text(
              'Low stock alerts · ${widget.standalone ? 'CA-POS Pro' : 'Premium'}',
            ),
            subtitle: const Text('Upgrade to view low-stock alerts.'),
            trailing: Chip(label: Text(widget.standalone ? 'Pro' : 'Premium')),
          ),
        );
      }
      if (snapshot.hasError) {
        return Card(
          child: ListTile(
            title: const Text('Low stock'),
            subtitle: Text('Report could not be loaded: ${snapshot.error}'),
          ),
        );
      }
      if (!snapshot.hasData) {
        return const Card(
          child: ListTile(
            title: Text('Low stock'),
            subtitle: LinearProgressIndicator(),
          ),
        );
      }
      final rows = snapshot.data!;
      return Card(
        child: ExpansionTile(
          title: Text('Low stock (${rows.length})'),
          subtitle: const Text('Tracked items at or below reorder level'),
          children: [
            if (rows.isEmpty)
              const ListTile(title: Text('No low-stock items.')),
            for (final row in rows)
              ListTile(
                dense: true,
                title: Text('${row['name']}'),
                subtitle: Text(
                  'SKU ${row['sku'] ?? '—'} · Stock ${row['stock_qty']} · Reorder at ${row['reorder_level']}',
                ),
              ),
          ],
        ),
      );
    },
  );

  Widget _reportsSection() => ListView(
    padding: const EdgeInsets.all(20),
    children: [
      Text('CSV exports', style: Theme.of(context).textTheme.headlineSmall),
      const SizedBox(height: 8),
      const Text(
        'Export sales for a selected date range or share the current active inventory catalog.',
      ),
      const SizedBox(height: 20),
      _profitReportCard(),
      _lowStockReportCard(),
      Card(
        child: ListTile(
          leading: const Icon(Icons.tune),
          title: const Text('Manual points adjustment'),
          subtitle: const Text(
            'Requires a verified Owner or Manager PIN and a reason.',
          ),
          trailing: FilledButton(
            onPressed: _working ? null : _adjustLoyaltyPoints,
            child: const Text('Adjust'),
          ),
        ),
      ),
      Card(
        child: ListTile(
          leading: const Icon(Icons.receipt_long_outlined),
          title: const Text('Sales Report CSV'),
          subtitle: Text(
            _salesDateRange == null
                ? 'Choose a date range before exporting.'
                : '${_salesDateRange!.start.toLocal().toString().split(' ').first} – ${_salesDateRange!.end.toLocal().toString().split(' ').first}',
          ),
          trailing: FilledButton.icon(
            onPressed: _working ? null : _exportSalesCsv,
            icon: const Icon(Icons.download_outlined),
            label: const Text('Export'),
          ),
        ),
      ),
      Card(
        child: ListTile(
          leading: const Icon(Icons.inventory_2_outlined),
          title: const Text('Inventory Catalog CSV'),
          subtitle: const Text(
            'Active products, prices, and stock quantities.',
          ),
          trailing: FilledButton.icon(
            onPressed: _working ? null : _exportInventoryCsv,
            icon: const Icon(Icons.download_outlined),
            label: const Text('Export'),
          ),
        ),
      ),
    ],
  );

  Widget _categoriesSection() {
    final categories = [..._categories]
      ..sort(
        (a, b) => _number(a['sort_order']).compareTo(_number(b['sort_order'])),
      );
    return Column(
      children: [
        _backofficeNotice(_canManageCatalog),
        _sectionHeading(
          description: widget.standalone
              ? 'Organize products and control category ordering.'
              : 'Browse categories and product counts.',
          onAdd: _canManageCatalog && (widget.standalone || _online)
              ? () => _editCategory()
              : null,
          addLabel: 'Add category',
        ),
        Expanded(
          child: PosRecordList(
            itemCount: categories.length,
            emptyLabel: 'No categories recorded.',
            itemBuilder: (context, index) {
              final category = categories[index];
              return Builder(
                builder: (context) {
                  final count = _products
                      .where(
                        (product) =>
                            product['category_id'] == category['id'] &&
                            product['is_active'] != false,
                      )
                      .length;
                  return ListTile(
                    leading: CircleAvatar(
                      backgroundColor: _colorFromHex(
                        '${category['color'] ?? '#64748b'}',
                      ),
                      child: const Icon(
                        Icons.category_outlined,
                        color: Colors.white,
                      ),
                    ),
                    title: Text('${category['name']}'),
                    subtitle: Text(
                      '$count active products · ${category['slug']}',
                    ),
                    trailing:
                        _canManageCatalog && (widget.standalone || _online)
                        ? PopupMenuButton<String>(
                            onSelected: (action) {
                              if (action == 'edit') _editCategory(category);
                              if (action == 'delete') {
                                _deleteCategory(category);
                              }
                            },
                            itemBuilder: (_) => [
                              PopupMenuItem(
                                enabled: _online,
                                value: 'edit',
                                child: Text('Edit'),
                              ),
                              PopupMenuItem(
                                enabled: _online,
                                value: 'delete',
                                child: Text('Delete'),
                              ),
                            ],
                          )
                        : null,
                    onTap: widget.standalone
                        ? () => _editCategory(category)
                        : _canManageCatalog && _online
                        ? () => _editCategory(category)
                        : null,
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _stockSection() {
    final movements = _movements.where((movement) {
      return (_movementProductId == null ||
              movement['product_id'] == _movementProductId) &&
          (_movementType == null || movement['movement_type'] == _movementType);
    }).toList();
    return Column(
      children: [
        _backofficeNotice(_canAdjustStock),
        _sectionHeading(
          description: widget.standalone
              ? 'Record audited stock-in, adjustments, and losses.'
              : 'Review stock-in, adjustments, and loss history.',
          onAdd: _canAdjustStock && (widget.standalone || _online)
              ? _addStockMovement
              : null,
          addLabel: 'Record movement',
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Wrap(
            spacing: 12,
            children: [
              DropdownButton<int?>(
                value: _movementProductId,
                hint: const Text('All products'),
                items: [
                  const DropdownMenuItem<int?>(
                    value: null,
                    child: Text('All products'),
                  ),
                  for (final product in _products)
                    DropdownMenuItem<int?>(
                      value: product['id'] as int,
                      child: Text('${product['name']}'),
                    ),
                ],
                onChanged: (value) =>
                    setState(() => _movementProductId = value),
              ),
              DropdownButton<String?>(
                value: _movementType,
                hint: const Text('All movement types'),
                items: const [
                  DropdownMenuItem<String?>(
                    value: null,
                    child: Text('All types'),
                  ),
                  DropdownMenuItem(value: 'stock_in', child: Text('Stock-In')),
                  DropdownMenuItem(
                    value: 'adjustment_add',
                    child: Text('Adjustment +'),
                  ),
                  DropdownMenuItem(
                    value: 'adjustment_sub',
                    child: Text('Adjustment −'),
                  ),
                  DropdownMenuItem(
                    value: 'damage_loss',
                    child: Text('Damage / loss'),
                  ),
                ],
                onChanged: (value) => setState(() => _movementType = value),
              ),
            ],
          ),
        ),
        Expanded(
          child: PosRecordList(
            itemCount: movements.length,
            emptyLabel: 'No stock movements recorded.',
            itemBuilder: (context, index) {
              final movement = movements[index];
              final quantity = _number(movement['qty_change']);
              return ListTile(
                leading: Icon(
                  quantity >= 0 ? Icons.south_west : Icons.north_east,
                  color: quantity >= 0 ? AppColors.success : AppColors.warning,
                ),
                title: Text(
                  '${movement['product_name']} · ${movement['movement_type']}',
                ),
                subtitle: Text(
                  '${movement['qty_before']} → ${movement['qty_after']} · ${movement['performed_by_name'] ?? 'Staff'} · ${movement['reason'] ?? ''}',
                ),
                trailing: Text(
                  '${quantity > 0 ? '+' : ''}${quantity.toStringAsFixed(2)}',
                  style: AppTextStyles.quantity,
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _drawerSection() => Column(
    children: [
      const Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, 12),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text(
            'Append-only physical cash movements. E-wallet tenders are excluded.',
            style: TextStyle(color: AppColors.inkSecondary),
          ),
        ),
      ),
      Expanded(
        child: PosRecordList(
          itemCount: _drawerMovements.length,
          emptyLabel: 'No cash drawer movements recorded.',
          itemBuilder: (context, index) {
            final movement = _drawerMovements[index];
            final amount = _number(movement['amount_centavos']) / 100;
            return ListTile(
              leading: Icon(
                amount >= 0 ? Icons.south_west : Icons.north_east,
                color: amount >= 0 ? AppColors.success : AppColors.warning,
              ),
              title: Text(
                '${movement['movement_type']} · ${amount < 0 ? '-' : '+'}₱${_money(amount.abs())}',
                style: AppTextStyles.price,
              ),
              subtitle: Text(
                '${movement['event_key']}\n'
                'Shift ${movement['shift_id']} · ${movement['created_at']}\n'
                '${movement['authorized_by_role'] ?? movement['source_type']}'
                '${movement['authorized_by_user_id'] == null ? '' : ' · User ${movement['authorized_by_user_id']}'}'
                '${movement['reason'] == null ? '' : ' · ${movement['reason']}'}',
              ),
              isThreeLine: true,
            );
          },
        ),
      ),
    ],
  );

  Widget _staffSection() => Column(
    children: [
      _backofficeNotice(_canManageStaff),
      _sectionHeading(
        description: widget.standalone
            ? 'Manage staff access and salted offline PIN verifiers.'
            : 'Browse cached staff access and PIN status.',
        onAdd: _canManageStaff && (widget.standalone || _online)
            ? () => _editStaff()
            : null,
        addLabel: 'Add staff',
      ),
      Expanded(
        child: PosRecordList(
          itemCount: _staff.length,
          emptyLabel: 'No staff members recorded.',
          itemBuilder: (context, index) {
            final member = _staff[index];
            return ListTile(
              leading: CircleAvatar(child: Text(_staffInitial(member['name']))),
              title: Text('${member['name']}'),
              subtitle: Text(
                '${member['email'] == null ? '' : '${member['email']} · '}${member['role']} · ${member['is_active'] == false ? 'Inactive' : 'Active'} · POS ${member['has_pos_pin'] == true || _hasPin(member) ? 'PIN set' : 'No PIN'} · Manager ${member['has_manager_pin'] == true ? 'PIN set' : 'No PIN'}',
              ),
              trailing: _canManageStaff && (widget.standalone || _online)
                  ? const Icon(Icons.edit_outlined)
                  : null,
              onTap: _canManageStaff && (widget.standalone || _online)
                  ? () => _editStaff(member)
                  : null,
            );
          },
        ),
      ),
    ],
  );

  Widget _settingsSection() => _BackofficeSettingsForm(
    key: ValueKey('${_storeSettings['updated_at'] ?? ''}'),
    database: _db,
    printController: widget.printController,
    storeSettings: _storeSettings,
    receiptSettings: _receiptSettings,
    localProfile: _localProfile,
    fallbackStoreName: widget.storeName,
    standalone: widget.standalone,
    online: _online,
    userRole: widget.userRole,
    initialArea: widget.embedded ? _settingsArea : widget.initialSettingsArea,
    onSaveWorkspaceSettings: widget.onSaveWorkspaceSettings,
    onReload: _load,
    onSaved: () async {
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      widget.onThemeChanged('${_storeSettings['theme_seed_key'] ?? 'EMERALD'}');
      _notify('Settings saved.');
    },
  );

  Widget _backupSection() => ListView(
    padding: const EdgeInsets.all(20),
    children: [
      if (!widget.standalone)
        const Card(
          child: ListTile(
            leading: Icon(Icons.info_outline),
            title: Text('Cloud backup is not available in this workspace'),
            subtitle: Text(
              'These tools operate on the local database only. Cloud backup and restore endpoints are not available.',
            ),
          ),
        ),
      Icon(
        Icons.backup_outlined,
        size: 48,
        color: Theme.of(context).colorScheme.primary,
      ),
      const SizedBox(height: 12),
      Text(
        'Local database backup',
        style: Theme.of(context).textTheme.titleLarge,
      ),
      const SizedBox(height: 8),
      const Text(
        'The backup contains products, staff verifiers, settings, receipts, sequences, and pending local data. Store it securely.',
      ),
      const SizedBox(height: 16),
      if (_lastBackupAt != null) Text('Last backup: ${_lastBackupAt!}'),
      const SizedBox(height: 12),
      FilledButton.icon(
        onPressed: _working ? null : _exportBackup,
        icon: const Icon(Icons.ios_share),
        label: const Text('Export Local Backup'),
      ),
      const SizedBox(height: 12),
      OutlinedButton.icon(
        onPressed: _working || !widget.standalone ? null : _restoreBackup,
        icon: const Icon(Icons.restore),
        label: Text(
          widget.standalone
              ? 'Restore from Backup'
              : 'Restore (Standalone only)',
        ),
      ),
      if (_working) ...[
        const SizedBox(height: 16),
        const LinearProgressIndicator(),
      ],
    ],
  );

  static double _number(dynamic value) =>
      value is num ? value.toDouble() : double.tryParse('$value') ?? 0;

  static String _money(dynamic value) => _number(value).toStringAsFixed(2);

  static bool _hasPin(Map<String, dynamic> member) {
    final verifier = member['offline_verifier'];
    return verifier is Map &&
        verifier['salt'] is String &&
        verifier['hash'] is String;
  }

  static String _staffInitial(dynamic value) {
    final name = '${value ?? ''}'.trim();
    return name.isEmpty ? '?' : name.characters.first.toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.embedded &&
        _section == LocalBackofficeSection.settings &&
        !widget.settingsUnlocked) {
      return Column(
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: PosPageHeader(
              icon: Icons.settings_outlined,
              title: 'Settings',
              subtitle: 'Configure store and device behavior.',
            ),
          ),
          Expanded(child: _settingsLockedView()),
        ],
      );
    }
    if (_loading) {
      if (widget.embedded) {
        return const Center(child: CircularProgressIndicator());
      }
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (widget.embedded && _section == LocalBackofficeSection.settings) {
      return _settingsWorkspace();
    }
    if (widget.embedded) {
      final isCatalogSection =
          _section == LocalBackofficeSection.products ||
          _section == LocalBackofficeSection.categories;
      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: PosPageHeader(
              icon: isCatalogSection
                  ? Icons.category_outlined
                  : _icons[_section.index],
              title: isCatalogSection
                  ? 'Catalog & Categories'
                  : _labels[_section.index],
            ),
          ),
          if (isCatalogSection)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: SegmentedButton<LocalBackofficeSection>(
                  segments: const [
                    ButtonSegment(
                      value: LocalBackofficeSection.products,
                      label: Text('Products'),
                    ),
                    ButtonSegment(
                      value: LocalBackofficeSection.categories,
                      label: Text('Categories'),
                    ),
                  ],
                  selected: {_section},
                  onSelectionChanged: (value) {
                    final section = value.first;
                    setState(() => _section = section);
                    widget.onSectionChanged?.call(section);
                  },
                ),
              ),
            ),
          Expanded(child: _sectionBody()),
        ],
      );
    }
    final sections = _visibleSections;
    final selectedIndex = sections.indexOf(_section);
    final wideNavigation = MediaQuery.sizeOf(context).width >= 840;
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: !wideNavigation,
        title: Text(_labels[_section.index]),
        actions: [
          if (widget.settingsUnlocked && widget.onLockSettings != null)
            IconButton(
              tooltip: 'Lock Settings',
              onPressed: widget.onLockSettings,
              icon: const Icon(Icons.lock_outline),
            ),
          if (widget.onOpenAdminPortal != null)
            TextButton.icon(
              onPressed: widget.onOpenAdminPortal,
              icon: const Icon(Icons.open_in_browser_outlined),
              label: const Text('Web Admin Portal'),
            ),
          TextButton.icon(
            onPressed: () => Navigator.of(context).pop(true),
            icon: const Icon(Icons.arrow_back),
            label: const Text('Back to POS'),
          ),
        ],
      ),
      drawer: wideNavigation
          ? null
          : Drawer(
              child: SafeArea(
                child: ListView(
                  children: [
                    DrawerHeader(
                      child: Align(
                        alignment: Alignment.bottomLeft,
                        child: Text(
                          widget.standalone
                              ? 'Standalone Backoffice'
                              : 'Cloud Backoffice · Local Tools',
                        ),
                      ),
                    ),
                    for (final section in sections)
                      ListTile(
                        selected: _section == section,
                        leading: Icon(_icons[section.index]),
                        title: Text(_labels[section.index]),
                        onTap: () {
                          Navigator.of(context).pop();
                          setState(() => _section = section);
                        },
                      ),
                  ],
                ),
              ),
            ),
      body: SafeArea(
        top: false,
        minimum: const EdgeInsets.only(bottom: 12),
        child: LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxWidth < 840) return _sectionBody();
            return Row(
              children: [
                NavigationRail(
                  extended: true,
                  selectedIndex: selectedIndex,
                  labelType: NavigationRailLabelType.none,
                  onDestinationSelected: (index) {
                    setState(() => _section = sections[index]);
                  },
                  destinations: [
                    for (final section in sections)
                      NavigationRailDestination(
                        icon: Icon(_icons[section.index]),
                        label: Text(_labels[section.index]),
                      ),
                  ],
                ),
                const VerticalDivider(width: 1),
                Expanded(child: _sectionBody()),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _CategoryEditorDialog extends StatefulWidget {
  const _CategoryEditorDialog({this.category});

  final Map<String, dynamic>? category;

  @override
  State<_CategoryEditorDialog> createState() => _CategoryEditorDialogState();
}

class _CategoryEditorDialogState extends State<_CategoryEditorDialog> {
  late final TextEditingController _name;
  late final TextEditingController _sortOrder;
  late final TextEditingController _color;
  String? _error;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: '${widget.category?['name'] ?? ''}');
    _sortOrder = TextEditingController(
      text: '${widget.category?['sort_order'] ?? 0}',
    );
    _color = TextEditingController(
      text: '${widget.category?['color'] ?? '#64748b'}',
    );
  }

  @override
  void dispose() {
    _name.dispose();
    _sortOrder.dispose();
    _color.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    final sort = int.tryParse(_sortOrder.text);
    final color = _color.text.trim();
    if (name.isEmpty ||
        sort == null ||
        !RegExp(r'^#[0-9A-Fa-f]{6}$').hasMatch(color)) {
      setState(() {
        _error =
            'Enter a name, whole-number sort order, and valid #RRGGBB color.';
      });
      return;
    }
    Navigator.pop(context, {
      'name': name,
      'sort_order': sort,
      'color': color.toLowerCase(),
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.category == null ? 'Add category' : 'Edit category'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: _name,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Name'),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _sortOrder,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'Sort order'),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _color,
                maxLength: 7,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  labelText: 'Category color',
                  hintText: '#64748b',
                  counterText: '',
                ),
              ),
            ),
            const SizedBox(width: 8),
            IconButton(
              tooltip: 'Choose category color',
              onPressed: () async {
                final selected = await showDialog<String>(
                  context: context,
                  builder: (_) =>
                      _CategoryColorPickerDialog(initialColor: _color.text),
                );
                if (!mounted || selected == null) return;
                setState(() => _color.text = selected);
              },
              style: IconButton.styleFrom(
                backgroundColor: _colorFromHex(_color.text),
              ),
              icon: const Icon(Icons.palette_outlined),
            ),
          ],
        ),
        if (_error != null)
          Align(
            alignment: Alignment.centerLeft,
            child: Text(
              _error!,
              style: const TextStyle(color: AppColors.danger),
            ),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _save, child: const Text('Save')),
    ],
  );
}

class _CategoryColorPickerDialog extends StatefulWidget {
  const _CategoryColorPickerDialog({required this.initialColor});

  final String initialColor;

  @override
  State<_CategoryColorPickerDialog> createState() =>
      _CategoryColorPickerDialogState();
}

class _CategoryColorPickerDialogState
    extends State<_CategoryColorPickerDialog> {
  static const _colors = [
    '#64748b',
    '#ef4444',
    '#f97316',
    '#f59e0b',
    '#eab308',
    '#84cc16',
    '#22c55e',
    '#10b981',
    '#14b8a6',
    '#06b6d4',
    '#0ea5e9',
    '#3b82f6',
    '#6366f1',
    '#8b5cf6',
    '#a855f7',
    '#ec4899',
    '#f43f5e',
    '#78716c',
  ];

  late final TextEditingController _customColor;
  String? _error;

  @override
  void initState() {
    super.initState();
    _customColor = TextEditingController(text: widget.initialColor);
  }

  @override
  void dispose() {
    _customColor.dispose();
    super.dispose();
  }

  void _saveCustomColor() {
    final value = _customColor.text.trim();
    if (!RegExp(r'^#[0-9A-Fa-f]{6}$').hasMatch(value)) {
      setState(() => _error = 'Enter a valid #RRGGBB color.');
      return;
    }
    Navigator.pop(context, value.toLowerCase());
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Choose category color'),
    content: SizedBox(
      width: 360,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          GridView.count(
            crossAxisCount: 6,
            shrinkWrap: true,
            mainAxisSpacing: 8,
            crossAxisSpacing: 8,
            children: [
              for (final color in _colors)
                IconButton(
                  tooltip: color,
                  onPressed: () => Navigator.pop(context, color),
                  style: IconButton.styleFrom(
                    backgroundColor: _colorFromHex(color),
                  ),
                  icon: widget.initialColor.toLowerCase() == color
                      ? const Icon(Icons.check, color: Colors.white)
                      : const SizedBox.shrink(),
                ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _customColor,
            maxLength: 7,
            onChanged: (_) => setState(() => _error = null),
            decoration: InputDecoration(
              labelText: 'Custom hex color',
              hintText: '#64748b',
              counterText: '',
              errorText: _error,
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _saveCustomColor, child: const Text('Use color')),
    ],
  );
}

Color _colorFromHex(String value) {
  if (!RegExp(r'^#[0-9A-Fa-f]{6}$').hasMatch(value)) {
    return const Color(0xFF64748B);
  }
  return Color(0xFF000000 | int.parse(value.substring(1), radix: 16));
}

class _ProductEditorDialog extends StatefulWidget {
  const _ProductEditorDialog({
    required this.categories,
    required this.scanBarcode,
    required this.canScanBarcode,
    required this.canCaptureImage,
    required this.canEditImages,
    required this.canEditVariants,
    this.product,
  });

  final List<Map<String, dynamic>> categories;
  final Future<String?> Function() scanBarcode;
  final bool canScanBarcode;
  final bool canCaptureImage;
  final bool canEditImages;
  final bool canEditVariants;
  final Map<String, dynamic>? product;

  @override
  State<_ProductEditorDialog> createState() => _ProductEditorDialogState();
}

class _ProductEditorDialogState extends State<_ProductEditorDialog> {
  late final TextEditingController _name;
  late final TextEditingController _sku;
  late final TextEditingController _barcode;
  late final TextEditingController _price;
  late final TextEditingController _cost;
  late final TextEditingController _reorderLevel;
  late final TextEditingController _stock;
  late final List<Map<String, dynamic>> _variants;
  int? _categoryId;
  String _taxCategory = 'standard';
  bool _trackInventory = true;
  bool _active = true;
  Uint8List? _imageBytes;
  bool _imageChanged = false;
  bool _imageBusy = false;
  String? _error;

  bool get _isNew => widget.product == null;

  @override
  void initState() {
    super.initState();
    final product = widget.product ?? const <String, dynamic>{};
    _name = TextEditingController(text: '${product['name'] ?? ''}');
    _sku = TextEditingController(text: '${product['sku'] ?? ''}');
    _barcode = TextEditingController(text: '${product['barcode'] ?? ''}');
    _price = TextEditingController(text: '${product['selling_price'] ?? ''}');
    _cost = TextEditingController(text: '${product['cost_price'] ?? ''}');
    _reorderLevel = TextEditingController(
      text: '${product['reorder_level'] ?? ''}',
    );
    _stock = TextEditingController(text: '${product['stock_qty'] ?? '0'}');
    final rawCategoryId = product['category_id'];
    _categoryId = rawCategoryId is num
        ? rawCategoryId.toInt()
        : int.tryParse('$rawCategoryId');
    _taxCategory = '${product['tax_category'] ?? 'standard'}';
    _trackInventory = product['track_inventory'] != false;
    _active = product['is_active'] != false;
    final image = product['image_blob'];
    _imageBytes = image is Uint8List ? image : null;
    _variants = product['variants'] is List
        ? List<Map<String, dynamic>>.from(
            (product['variants'] as List).whereType<Map>().map(
              (variant) => Map<String, dynamic>.from(variant),
            ),
          )
        : <Map<String, dynamic>>[];
  }

  @override
  void dispose() {
    _name.dispose();
    _sku.dispose();
    _barcode.dispose();
    _price.dispose();
    _cost.dispose();
    _reorderLevel.dispose();
    _stock.dispose();
    super.dispose();
  }

  Future<void> _scan() async {
    final barcode = await widget.scanBarcode();
    if (!mounted || barcode == null) return;
    setState(() => _barcode.text = barcode);
  }

  Future<void> _pickProductImage({required bool capture}) async {
    setState(() {
      _imageBusy = true;
      _error = null;
    });
    try {
      Uint8List? bytes;
      if (capture) {
        final image = await ImagePicker().pickImage(
          source: ImageSource.camera,
          maxWidth: 512,
          maxHeight: 512,
          imageQuality: 85,
        );
        if (image != null) bytes = await image.readAsBytes();
      } else {
        final selection = await FilePicker.platform.pickFiles(
          type: FileType.image,
          withData: true,
        );
        if (selection != null) {
          final file = selection.files.single;
          bytes = file.bytes;
          if (bytes == null && file.path != null) {
            bytes = await File(file.path!).readAsBytes();
          }
        }
      }
      if (!mounted || bytes == null) return;
      final normalized = PosImageCodec.normalize(
        bytes,
        PosImageKind.productThumbnail,
      );
      setState(() {
        _imageBytes = normalized;
        _imageChanged = true;
      });
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Product image could not be loaded: $error');
      }
    } finally {
      if (mounted) setState(() => _imageBusy = false);
    }
  }

  void _clearProductImage() {
    setState(() {
      _imageBytes = null;
      _imageChanged = true;
    });
  }

  Future<void> _editVariant([Map<String, dynamic>? variant]) async {
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _VariantEditorDialog(variant: variant),
    );
    if (!mounted || result == null) return;
    setState(() {
      if (variant == null) {
        _variants.add(result);
      } else {
        final index = _variants.indexOf(variant);
        _variants[index] = result;
      }
    });
  }

  void _save() {
    final price = double.tryParse(_price.text);
    final cost = _cost.text.trim().isEmpty ? null : double.tryParse(_cost.text);
    final reorderLevel = _reorderLevel.text.trim().isEmpty
        ? null
        : double.tryParse(_reorderLevel.text);
    final stock = double.tryParse(_stock.text);
    if (_name.text.trim().isEmpty ||
        price == null ||
        !price.isFinite ||
        price < 0 ||
        (cost != null && (!cost.isFinite || cost < 0)) ||
        (reorderLevel != null &&
            (!reorderLevel.isFinite || reorderLevel < 0)) ||
        (_isNew &&
            (_trackInventory &&
                (stock == null || !stock.isFinite || stock < 0)))) {
      setState(
        () => _error = 'Enter a name and valid non-negative prices/stock.',
      );
      return;
    }
    Navigator.pop(context, {
      ...?widget.product,
      '_product_image_changed': _imageChanged,
      '_product_image_bytes': _imageBytes,
      'name': _name.text.trim(),
      'category_id': _categoryId,
      'sku': _sku.text.trim(),
      'barcode': _barcode.text.trim(),
      'selling_price': price,
      'cost_price': cost,
      'reorder_level': reorderLevel,
      'tax_category': _taxCategory,
      'track_inventory': _trackInventory,
      if (_isNew) 'stock_qty': _trackInventory ? stock ?? 0 : 0,
      'is_active': _active,
      'variants': _variants,
    });
  }

  Widget _sectionLabel(String label) => Padding(
    padding: const EdgeInsets.fromLTRB(0, 12, 0, 8),
    child: Align(
      alignment: AlignmentDirectional.centerStart,
      child: Text(
        label,
        style: Theme.of(context).textTheme.titleSmall
            ?.copyWith(fontWeight: FontWeight.w700),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(_isNew ? 'Add product' : 'Edit product'),
    content: SizedBox(
      width: 520,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.65,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.canEditImages) ...[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(AppRadius.control),
                      child: Container(
                        width: 88,
                        height: 88,
                        color: AppColors.surfaceSubtle,
                        alignment: Alignment.center,
                        child: _imageBusy
                            ? const CircularProgressIndicator()
                            : _imageBytes == null
                            ? const Icon(
                                Icons.inventory_2_outlined,
                                size: 32,
                                color: AppColors.inkMuted,
                              )
                            : Image.memory(
                                _imageBytes!,
                                fit: BoxFit.cover,
                                width: 88,
                                height: 88,
                                errorBuilder: (_, _, _) => const Icon(
                                  Icons.broken_image_outlined,
                                  color: AppColors.inkMuted,
                                ),
                              ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Product image',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 4),
                          const Text(
                            'Choose an image or take a photo. It will be resized for the local catalog.',
                            style: TextStyle(
                              color: AppColors.inkSecondary,
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: [
                              TextButton.icon(
                                onPressed: _imageBusy
                                    ? null
                                    : () => _pickProductImage(capture: false),
                                icon: const Icon(Icons.photo_library_outlined),
                                label: const Text('Choose'),
                              ),
                              if (widget.canCaptureImage)
                                TextButton.icon(
                                  onPressed: _imageBusy
                                      ? null
                                      : () => _pickProductImage(capture: true),
                                  icon: const Icon(Icons.photo_camera_outlined),
                                  label: const Text('Take photo'),
                                ),
                              if (_imageBytes != null)
                                TextButton(
                                  onPressed: _imageBusy
                                      ? null
                                      : _clearProductImage,
                                  child: const Text('Remove'),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              _sectionLabel('Product details'),
              TextField(
                controller: _name,
                autofocus: true,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Name *'),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<int?>(
                initialValue: _categoryId,
                decoration: const InputDecoration(
                  labelText: 'Category',
                  filled: true,
                  fillColor: AppColors.canvas,
                ),
                items: [
                  const DropdownMenuItem<int?>(
                    value: null,
                    child: Text('Uncategorized'),
                  ),
                  for (final category in widget.categories)
                    DropdownMenuItem<int?>(
                      value: category['id'] as int,
                      child: Text('${category['name']}'),
                    ),
                ],
                onChanged: (value) => setState(() => _categoryId = value),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _sku,
                decoration: const InputDecoration(labelText: 'SKU'),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _barcode,
                      decoration: const InputDecoration(labelText: 'Barcode'),
                    ),
                  ),
                  if (widget.canScanBarcode)
                    IconButton(
                      tooltip: 'Scan barcode',
                      onPressed: _scan,
                      icon: const Icon(Icons.qr_code_scanner),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              _sectionLabel('Pricing & inventory'),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _price,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Selling price *',
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: _cost,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Cost price (optional)',
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _reorderLevel,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  labelText: 'Reorder level (optional)',
                ),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                initialValue: _taxCategory,
                decoration: const InputDecoration(labelText: 'Tax category'),
                items: const [
                  DropdownMenuItem(value: 'standard', child: Text('Standard')),
                  DropdownMenuItem(value: 'exempt', child: Text('Exempt')),
                  DropdownMenuItem(
                    value: 'zero_rated',
                    child: Text('Zero-rated'),
                  ),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => _taxCategory = value);
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Track inventory'),
                value: _trackInventory,
                onChanged: (value) => setState(() => _trackInventory = value),
              ),
              if (_isNew && _trackInventory)
                TextField(
                  controller: _stock,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(labelText: 'Initial stock'),
                ),
              if (!_isNew)
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Use Stock-In & Adjustments to change stock.',
                    style: TextStyle(color: AppColors.inkSecondary),
                  ),
                ),
              _sectionLabel('Availability'),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Active'),
                value: _active,
                onChanged: (value) => setState(() => _active = value),
              ),
              if (widget.canEditVariants) ...[
                const SizedBox(height: 8),
                const Divider(),
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Variants',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () => _editVariant(),
                      icon: const Icon(Icons.add),
                      label: const Text('Add'),
                    ),
                  ],
                ),
                for (final variant in _variants)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text('${variant['name']}'),
                    subtitle: Text(
                      '₱${_ProductEditorDialogState._money(variant['selling_price'])} · Stock ${_ProductEditorDialogState._number(variant['stock_qty']).toStringAsFixed(2)} · ${variant['is_active'] == false ? 'Inactive' : 'Active'}',
                    ),
                    trailing: IconButton(
                      icon: const Icon(Icons.edit_outlined),
                      onPressed: () => _editVariant(variant),
                    ),
                  ),
              ],
              if (_error != null)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _error!,
                    style: const TextStyle(color: AppColors.danger),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _save, child: const Text('Save product')),
    ],
  );

  static String _money(dynamic value) =>
      (value is num ? value.toDouble() : double.tryParse('$value') ?? 0)
          .toStringAsFixed(2);

  static double _number(dynamic value) =>
      value is num ? value.toDouble() : double.tryParse('$value') ?? 0;
}

class _VariantEditorDialog extends StatefulWidget {
  const _VariantEditorDialog({this.variant});

  final Map<String, dynamic>? variant;

  @override
  State<_VariantEditorDialog> createState() => _VariantEditorDialogState();
}

class _VariantEditorDialogState extends State<_VariantEditorDialog> {
  late final TextEditingController _name;
  late final TextEditingController _sku;
  late final TextEditingController _barcode;
  late final TextEditingController _price;
  late final TextEditingController _cost;
  late final TextEditingController _reorderLevel;
  late final TextEditingController _stock;
  bool _active = true;

  @override
  void initState() {
    super.initState();
    final variant = widget.variant ?? const <String, dynamic>{};
    _name = TextEditingController(text: '${variant['name'] ?? ''}');
    _sku = TextEditingController(text: '${variant['sku'] ?? ''}');
    _barcode = TextEditingController(text: '${variant['barcode'] ?? ''}');
    _price = TextEditingController(text: '${variant['selling_price'] ?? ''}');
    _cost = TextEditingController(text: '${variant['cost_price'] ?? ''}');
    _reorderLevel = TextEditingController(
      text: '${variant['reorder_level'] ?? ''}',
    );
    _stock = TextEditingController(text: '${variant['stock_qty'] ?? '0'}');
    _active = variant['is_active'] != false;
  }

  @override
  void dispose() {
    _name.dispose();
    _sku.dispose();
    _barcode.dispose();
    _price.dispose();
    _cost.dispose();
    _reorderLevel.dispose();
    _stock.dispose();
    super.dispose();
  }

  void _save() {
    final price = double.tryParse(_price.text);
    final cost = _cost.text.trim().isEmpty ? null : double.tryParse(_cost.text);
    final reorderLevel = _reorderLevel.text.trim().isEmpty
        ? null
        : double.tryParse(_reorderLevel.text);
    final stock = double.tryParse(_stock.text);
    if (_name.text.trim().isEmpty ||
        price == null ||
        price < 0 ||
        (cost != null && (!cost.isFinite || cost < 0)) ||
        (reorderLevel != null &&
            (!reorderLevel.isFinite || reorderLevel < 0)) ||
        stock == null ||
        !stock.isFinite ||
        stock < 0) {
      return;
    }
    Navigator.pop(context, {
      ...?widget.variant,
      'name': _name.text.trim(),
      'sku': _sku.text.trim(),
      'barcode': _barcode.text.trim(),
      'selling_price': price,
      'cost_price': cost,
      'reorder_level': reorderLevel,
      'stock_qty': stock,
      'track_inventory': true,
      'is_active': _active,
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.variant == null ? 'Add variant' : 'Edit variant'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'Variant details',
            style: Theme.of(context).textTheme.titleSmall
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _name,
            decoration: const InputDecoration(labelText: 'Name *'),
          ),
          const SizedBox(height: 8),
          Text(
            'Pricing',
            style: Theme.of(context).textTheme.titleSmall
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _sku,
            decoration: const InputDecoration(labelText: 'SKU'),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _barcode,
            decoration: const InputDecoration(labelText: 'Barcode'),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _price,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Selling price *'),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _cost,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Cost price (optional)',
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _reorderLevel,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Reorder level (optional)',
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _stock,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Initial stock',
              helperText: 'Use Stock-In & Adjustments after creation.',
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Availability',
            style: Theme.of(context).textTheme.titleSmall
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Active'),
            value: _active,
            onChanged: (value) => setState(() => _active = value),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _save, child: const Text('Save variant')),
    ],
  );
}

class _PointsAdjustmentDialog extends StatefulWidget {
  const _PointsAdjustmentDialog({required this.customers});

  final List<Map<String, dynamic>> customers;

  @override
  State<_PointsAdjustmentDialog> createState() =>
      _PointsAdjustmentDialogState();
}

class _PointsAdjustmentDialogState extends State<_PointsAdjustmentDialog> {
  late String _customerId;
  final _delta = TextEditingController();
  final _reason = TextEditingController();
  String? _error;

  @override
  void initState() {
    super.initState();
    _customerId = '${widget.customers.first['id']}';
  }

  @override
  void dispose() {
    _delta.dispose();
    _reason.dispose();
    super.dispose();
  }

  void _save() {
    final delta = int.tryParse(_delta.text.trim());
    if (delta == null || delta == 0 || _reason.text.trim().isEmpty) {
      setState(() => _error = 'Enter non-zero whole points and a reason.');
      return;
    }
    Navigator.pop(context, {
      'customer_id': _customerId,
      'points_delta': delta,
      'reason': _reason.text.trim(),
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Adjust loyalty points'),
    content: SizedBox(
      width: 420,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          DropdownButtonFormField<String>(
            initialValue: _customerId,
            decoration: const InputDecoration(labelText: 'Member'),
            items: [
              for (final customer in widget.customers)
                DropdownMenuItem(
                  value: '${customer['id']}',
                  child: Text(
                    '${customer['name']} · ${customer['points_balance']} pts',
                  ),
                ),
            ],
            onChanged: (value) {
              if (value != null) setState(() => _customerId = value);
            },
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _delta,
            keyboardType: const TextInputType.numberWithOptions(signed: true),
            decoration: const InputDecoration(
              labelText: 'Points (+ add / - subtract)',
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _reason,
            decoration: const InputDecoration(labelText: 'Reason'),
          ),
          if (_error != null)
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                _error!,
                style: const TextStyle(color: AppColors.danger),
              ),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _save, child: const Text('Record adjustment')),
    ],
  );
}

class _StaffEditorDialog extends StatefulWidget {
  const _StaffEditorDialog({this.member});

  final Map<String, dynamic>? member;

  @override
  State<_StaffEditorDialog> createState() => _StaffEditorDialogState();
}

class _StaffEditorDialogState extends State<_StaffEditorDialog> {
  late final TextEditingController _name;
  final _pin = TextEditingController();
  final _confirmPin = TextEditingController();
  late String _role;
  late bool _active;
  String? _error;

  @override
  void initState() {
    super.initState();
    final member = widget.member ?? const <String, dynamic>{};
    _name = TextEditingController(text: '${member['name'] ?? ''}');
    _role = switch (member['role']) {
      'tenant_admin' => 'owner',
      'manager' => 'manager',
      'cashier' => 'cashier',
      _ => widget.member == null ? 'cashier' : 'owner',
    };
    _active = member['is_active'] != false;
  }

  @override
  void dispose() {
    _name.dispose();
    _pin.dispose();
    _confirmPin.dispose();
    super.dispose();
  }

  void _save() {
    final pin = _pin.text;
    if (_name.text.trim().isEmpty ||
        (widget.member == null && !RegExp(r'^\d{4,6}$').hasMatch(pin)) ||
        (pin.isNotEmpty &&
            (!RegExp(r'^\d{4,6}$').hasMatch(pin) || pin != _confirmPin.text))) {
      setState(() => _error = 'Enter a name and matching 4–6 digit PIN.');
      return;
    }
    Navigator.pop(context, {
      ...?widget.member,
      'name': _name.text.trim(),
      'role': _role,
      'is_active': _active,
      if (pin.isNotEmpty) 'pin': pin,
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.member == null ? 'Add staff' : 'Edit staff'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _name,
            autofocus: true,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Name'),
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            initialValue: _role,
            decoration: const InputDecoration(labelText: 'Role'),
            items: const [
              DropdownMenuItem(value: 'owner', child: Text('Owner')),
              DropdownMenuItem(value: 'manager', child: Text('Manager')),
              DropdownMenuItem(value: 'cashier', child: Text('Cashier')),
            ],
            onChanged: (value) {
              if (value != null) setState(() => _role = value);
            },
          ),
          const SizedBox(height: 4),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Active'),
            value: _active,
            onChanged: (value) => setState(() => _active = value),
          ),
          const SizedBox(height: 4),
          TextField(
            controller: _pin,
            obscureText: true,
            keyboardType: TextInputType.number,
            maxLength: 6,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: widget.member == null ? 'PIN *' : 'New PIN (optional)',
              counterText: '',
            ),
          ),
          if (_pin.text.isNotEmpty) const SizedBox(height: 8),
          if (_pin.text.isNotEmpty)
            TextField(
              controller: _confirmPin,
              obscureText: true,
              keyboardType: TextInputType.number,
              maxLength: 6,
              decoration: const InputDecoration(
                labelText: 'Confirm PIN',
                counterText: '',
              ),
            ),
          if (_error != null)
            Text(_error!, style: const TextStyle(color: AppColors.danger)),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _save, child: const Text('Save staff')),
    ],
  );
}

class _CloudStaffEditorDialog extends StatefulWidget {
  const _CloudStaffEditorDialog({required this.stores, this.member});

  final List<Map<String, dynamic>> stores;
  final Map<String, dynamic>? member;

  @override
  State<_CloudStaffEditorDialog> createState() =>
      _CloudStaffEditorDialogState();
}

class _CloudStaffEditorDialogState extends State<_CloudStaffEditorDialog> {
  late final TextEditingController _name;
  late final TextEditingController _email;
  final _password = TextEditingController();
  final _managerPin = TextEditingController();
  final _confirmManagerPin = TextEditingController();
  final _posPin = TextEditingController();
  final _confirmPosPin = TextEditingController();
  final _selectedStores = <String>{};
  late String _role;
  late bool _active;
  bool _showPasswordField = false;
  bool _clearManagerPin = false;
  bool _clearPosPin = false;
  String? _error;

  bool get _isNew => widget.member == null;

  @override
  void initState() {
    super.initState();
    final member = widget.member ?? const <String, dynamic>{};
    _name = TextEditingController(text: '${member['name'] ?? ''}');
    _email = TextEditingController(text: '${member['email'] ?? ''}');
    _role = switch (member['role']) {
      'tenant_admin' || 'owner' => 'tenant_admin',
      'manager' => 'manager',
      'tenant_user' || 'cashier' => 'tenant_user',
      _ => 'tenant_user',
    };
    _active = member['is_active'] != false;
    final assignedStores = member['store_uuids'];
    if (assignedStores is List) {
      _selectedStores.addAll(assignedStores.map((value) => '$value'));
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _password.dispose();
    _managerPin.dispose();
    _confirmManagerPin.dispose();
    _posPin.dispose();
    _confirmPosPin.dispose();
    super.dispose();
  }

  bool _validPin(String value) =>
      value.isEmpty || RegExp(r'^\d{4,6}$').hasMatch(value);

  void _save() {
    final email = _email.text.trim();
    final password = _password.text;
    if (_name.text.trim().isEmpty ||
        !RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email) ||
        (_isNew && password.length < 8) ||
        (_role != 'tenant_admin' && _selectedStores.isEmpty) ||
        !_validPin(_managerPin.text) ||
        !_validPin(_posPin.text) ||
        (_managerPin.text.isNotEmpty &&
            _managerPin.text != _confirmManagerPin.text) ||
        (_posPin.text.isNotEmpty && _posPin.text != _confirmPosPin.text) ||
        (_role == 'tenant_user' && _managerPin.text.isNotEmpty)) {
      setState(() {
        _error = 'Check the name, email, password, store assignment, and PIN fields.';
      });
      return;
    }
    Navigator.pop(context, {
      'name': _name.text.trim(),
      'email': email,
      'role': _role,
      'is_active': _active,
      'store_uuids': _role == 'tenant_admin'
          ? <String>[]
          : _selectedStores.toList(),
      if (password.isNotEmpty) 'password': password,
      if (_managerPin.text.isNotEmpty) 'manager_pin': _managerPin.text,
      if (_posPin.text.isNotEmpty) 'pos_pin': _posPin.text,
      if (_clearManagerPin) 'clear_manager_pin': true,
      if (_clearPosPin) 'clear_pos_pin': true,
    });
  }

  Widget _pinField({
    required String label,
    required TextEditingController controller,
    required ValueChanged<String> onChanged,
  }) => TextField(
    controller: controller,
    enabled: label != 'Manager PIN' || _role != 'tenant_user',
    obscureText: true,
    keyboardType: TextInputType.number,
    maxLength: 6,
    onChanged: onChanged,
    decoration: InputDecoration(labelText: label, counterText: ''),
  );

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(_isNew ? 'Add Cloud staff' : 'Edit Cloud staff'),
    content: SizedBox(
      width: 480,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _name,
              autofocus: true,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Name'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _email,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(labelText: 'Email'),
            ),
            if (_isNew || _showPasswordField) ...[
              const SizedBox(height: 10),
              TextField(
                controller: _password,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: _isNew ? 'Temporary password *' : 'New password',
                  helperText: _isNew ? 'At least 8 characters' : null,
                ),
              ),
            ] else
              TextButton(
                onPressed: () => setState(() => _showPasswordField = true),
                child: const Text('Change password'),
              ),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              initialValue: _role,
              decoration: const InputDecoration(labelText: 'Role'),
              items: const [
                DropdownMenuItem(value: 'tenant_admin', child: Text('Owner')),
                DropdownMenuItem(value: 'manager', child: Text('Manager')),
                DropdownMenuItem(
                  value: 'tenant_user',
                  child: Text('Cashier / Staff'),
                ),
              ],
              onChanged: (value) {
                if (value == null) return;
                setState(() {
                  _role = value;
                  if (_role == 'tenant_admin') {
                    _selectedStores.clear();
                  } else if (_role == 'tenant_user') {
                    _managerPin.clear();
                    _confirmManagerPin.clear();
                    _clearManagerPin = false;
                  }
                });
              },
            ),
            if (_role != 'tenant_admin') ...[
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Assigned stores',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              if (widget.stores.isEmpty)
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text('No stores are available for assignment.'),
                ),
              for (final store in widget.stores)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('${store['name']}'),
                  value: _selectedStores.contains('${store['store_uuid']}'),
                  onChanged: (selected) {
                    final uuid = '${store['store_uuid']}';
                    setState(() {
                      if (selected == true) {
                        _selectedStores.add(uuid);
                      } else {
                        _selectedStores.remove(uuid);
                      }
                    });
                  },
                ),
            ],
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Active'),
              value: _active,
              onChanged: (value) => setState(() => _active = value),
            ),
            const Divider(),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'POS and Manager PINs',
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            _pinField(
              label: 'Manager PIN',
              controller: _managerPin,
              onChanged: (value) => setState(() {
                if (value.isNotEmpty) _clearManagerPin = false;
              }),
            ),
            if (_managerPin.text.isNotEmpty)
              _pinField(
                label: 'Confirm Manager PIN',
                controller: _confirmManagerPin,
                onChanged: (_) => setState(() {}),
              ),
            if (!_isNew && widget.member?['has_manager_pin'] == true)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Clear Manager PIN'),
                value: _clearManagerPin,
                onChanged: _role == 'tenant_user'
                    ? null
                    : (value) =>
                          setState(() => _clearManagerPin = value == true),
              ),
            _pinField(
              label: 'POS PIN',
              controller: _posPin,
              onChanged: (value) => setState(() {
                if (value.isNotEmpty) _clearPosPin = false;
              }),
            ),
            if (_posPin.text.isNotEmpty)
              _pinField(
                label: 'Confirm POS PIN',
                controller: _confirmPosPin,
                onChanged: (_) => setState(() {}),
              ),
            if (!_isNew && widget.member?['has_pos_pin'] == true)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Clear POS PIN'),
                value: _clearPosPin,
                onChanged: (value) =>
                    setState(() => _clearPosPin = value == true),
              ),
            if (_error != null)
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _error!,
                  style: const TextStyle(color: AppColors.danger),
                ),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _save, child: const Text('Save staff')),
    ],
  );
}

class _StockMovementDialog extends StatefulWidget {
  const _StockMovementDialog({
    required this.products,
    required this.cloudMode,
    this.initialProductId,
    this.initialMovementType,
  });

  final List<Map<String, dynamic>> products;
  final bool cloudMode;
  final int? initialProductId;
  final String? initialMovementType;

  @override
  State<_StockMovementDialog> createState() => _StockMovementDialogState();
}

class _StockMovementDialogState extends State<_StockMovementDialog> {
  final _quantity = TextEditingController();
  final _unitCost = TextEditingController();
  final _batch = TextEditingController();
  final _expiry = TextEditingController();
  final _reason = TextEditingController();
  late int? _productId;
  late String _movementType;
  String? _error;

  @override
  void initState() {
    super.initState();
    _productId = widget.initialProductId;
    _productId ??= widget.products.first['id'] as int;
    _movementType = widget.initialMovementType ?? 'stock_in';
  }

  @override
  void dispose() {
    _quantity.dispose();
    _unitCost.dispose();
    _batch.dispose();
    _expiry.dispose();
    _reason.dispose();
    super.dispose();
  }

  void _save() {
    final quantity = double.tryParse(_quantity.text);
    final unitCost = _unitCost.text.trim().isEmpty
        ? null
        : double.tryParse(_unitCost.text);
    if (_productId == null ||
        quantity == null ||
        !quantity.isFinite ||
        quantity <= 0 ||
        (unitCost != null && (!unitCost.isFinite || unitCost < 0)) ||
        (widget.cloudMode && _reason.text.trim().isEmpty)) {
      setState(
        () => _error =
            'Enter a product, positive quantity${widget.cloudMode ? ', and reason' : ''}.',
      );
      return;
    }
    Navigator.pop(context, {
      'product_id': _productId,
      'movement_type': _movementType,
      'quantity': quantity,
      'unit_cost': unitCost,
      'batch_number': _batch.text.trim(),
      'expiry_date': _expiry.text.trim(),
      'reason': _reason.text.trim(),
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Stock-In & Adjustment'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          DropdownButtonFormField<int>(
            initialValue: _productId,
            decoration: const InputDecoration(labelText: 'Product'),
            items: [
              for (final product in widget.products)
                DropdownMenuItem(
                  value: product['id'] as int,
                  child: Text('${product['name']}'),
                ),
            ],
            onChanged: (value) => setState(() => _productId = value),
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            initialValue: _movementType,
            decoration: const InputDecoration(labelText: 'Movement type'),
            items: const [
              DropdownMenuItem(value: 'stock_in', child: Text('Stock-In')),
              DropdownMenuItem(
                value: 'adjustment_add',
                child: Text('Adjustment - Add'),
              ),
              DropdownMenuItem(
                value: 'adjustment_sub',
                child: Text('Adjustment - Subtract'),
              ),
              DropdownMenuItem(
                value: 'damage_loss',
                child: Text('Damage / Loss'),
              ),
            ],
            onChanged: (value) {
              if (value != null) setState(() => _movementType = value);
            },
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _quantity,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Quantity'),
          ),
          const SizedBox(height: 8),
          if (!widget.cloudMode)
            TextField(
              controller: _unitCost,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(
                labelText: 'Unit cost (optional)',
              ),
            ),
          const SizedBox(height: 8),
          TextField(
            controller: _batch,
            decoration: const InputDecoration(labelText: 'Batch number'),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _expiry,
            decoration: const InputDecoration(
              labelText: 'Expiry date (YYYY-MM-DD)',
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _reason,
            decoration: InputDecoration(
              labelText: widget.cloudMode ? 'Reason *' : 'Reason',
            ),
          ),
          if (_error != null)
            Text(_error!, style: const TextStyle(color: AppColors.danger)),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _save, child: const Text('Record')),
    ],
  );
}

class _BackofficeSettingsForm extends StatefulWidget {
  const _BackofficeSettingsForm({
    super.key,
    this.initialArea,
    required this.database,
    required this.printController,
    required this.storeSettings,
    required this.receiptSettings,
    required this.localProfile,
    required this.fallbackStoreName,
    required this.standalone,
    required this.online,
    required this.userRole,
    required this.onSaveWorkspaceSettings,
    required this.onReload,
    required this.onSaved,
  });

  final LocalBackofficeSettingsArea? initialArea;
  final PosDatabase database;
  final PosPrintController printController;
  final Map<String, dynamic> storeSettings;
  final Map<String, dynamic> receiptSettings;
  final Map<String, dynamic>? localProfile;
  final String fallbackStoreName;
  final bool standalone;
  final bool online;
  final String userRole;
  final Future<void> Function(Map<String, dynamic> settings)
  onSaveWorkspaceSettings;
  final Future<void> Function() onReload;
  final Future<void> Function() onSaved;

  @override
  State<_BackofficeSettingsForm> createState() =>
      _BackofficeSettingsFormState();
}

class _BackofficeSettingsFormState extends State<_BackofficeSettingsForm> {
  static const _storeModes = {
    'retail': 'Retail',
    'cafe': 'Cafe',
    'restaurant': 'Restaurant',
    'specialty_expiry': 'Pharmacy & Specialty',
    'service': 'Services',
    'weight_bulk': 'Weight & Bulk',
  };

  late final TextEditingController _storeName;
  late final TextEditingController _address;
  late final TextEditingController _contact;
  late final TextEditingController _tin;
  late final TextEditingController _header;
  late final TextEditingController _footer;
  late final TextEditingController _prefix;
  late final TextEditingController _vatRate;
  late final TextEditingController _discountPinThreshold;
  late final TextEditingController _loyaltySpend;
  late final TextEditingController _loyaltyRedeemValue;
  late final TextEditingController _printerTarget;
  late final TextEditingController _printerFooter;
  final TextEditingController _licenseKey = TextEditingController();
  late String _paperWidth;
  late String _taxRegime;
  late String _storeMode;
  late String _posViewMode;
  late String _themeSeedKey;
  late bool _allowNegative;
  late bool _requireVoidPin;
  late bool _loyaltyEnabled;
  late bool _showProductImages;
  late bool _printerEnabled;
  late bool _openDrawerOnCash;
  late String _printerTransport;
  late int _printerPaperMm;
  late int _drawerKickPin;
  late Map<String, dynamic> _paymentConfig;
  String _storeUuid = '';
  String _licenseStatus = 'FREE PLAN';
  String _billingStatus = 'Unknown';
  String? _licensee;
  DateTime? _licenseExpiresAt;
  int _activeSkuCount = 0;
  StoreEntitlements _entitlements = const StoreEntitlements.free();
  CloudEntitlements _cloudEntitlements = const CloudEntitlements.free();
  bool _saving = false;
  bool _activatingLicense = false;
  bool _reloadRequired = false;
  String? _error;
  String? _licenseError;

  bool _showsArea(LocalBackofficeSettingsArea area) =>
      widget.initialArea == null || widget.initialArea == area;

  @override
  void initState() {
    super.initState();
    final receipt = widget.receiptSettings;
    final profile = widget.localProfile ?? const <String, dynamic>{};
    final store = widget.storeSettings;
    _storeName = TextEditingController(
      text:
          '${receipt['store_name'] ?? profile['store_name'] ?? widget.fallbackStoreName}',
    );
    _address = TextEditingController(
      text: '${receipt['receipt_address'] ?? profile['address'] ?? ''}',
    );
    _contact = TextEditingController(
      text: '${receipt['receipt_contact'] ?? profile['contact_number'] ?? ''}',
    );
    _tin = TextEditingController(
      text:
          '${receipt['receipt_tin'] ?? receipt['tin'] ?? profile['tin'] ?? ''}',
    );
    _header = TextEditingController(
      text:
          '${receipt['receipt_header_note'] ?? receipt['receipt_header'] ?? ''}',
    );
    _footer = TextEditingController(
      text: '${receipt['receipt_footer_note'] ?? ''}',
    );
    _prefix = TextEditingController(
      text: '${receipt['receipt_prefix'] ?? 'SI'}',
    );
    _vatRate = TextEditingController(text: '${store['vat_rate'] ?? 12}');
    _discountPinThreshold = TextEditingController(
      text: '${store['manual_discount_pin_threshold'] ?? 0}',
    );
    _loyaltySpend = TextEditingController(
      text: store['loyalty_spend_centavos_per_point'] is num
          ? '${(store['loyalty_spend_centavos_per_point'] as num) / 100}'
          : '100',
    );
    _loyaltyRedeemValue = TextEditingController(
      text: store['loyalty_redeem_centavos_per_point'] is num
          ? '${(store['loyalty_redeem_centavos_per_point'] as num) / 100}'
          : '1',
    );
    _printerTarget = TextEditingController(
      text: '${store['printer_target'] ?? ''}',
    );
    _printerFooter = TextEditingController(
      text: '${store['receipt_footer_text'] ?? 'Thank you for your purchase!'}',
    );
    _paperWidth = '${receipt['receipt_paper_width'] ?? '58mm'}';
    final storeMode =
        '${receipt['store_mode'] ?? store['store_mode'] ?? 'retail'}';
    _storeMode = _storeModes.containsKey(storeMode) ? storeMode : 'retail';
    final paymentConfig = store['payment_config'];
    _paymentConfig = paymentConfig is Map
        ? Map<String, dynamic>.from(paymentConfig)
        : <String, dynamic>{};
    _allowNegative = store['allow_negative_stock'] != false;
    _requireVoidPin = store['require_pin_for_line_void'] == true;
    _loyaltyEnabled = store['loyalty_enabled'] == true;
    _taxRegime =
        '${store['tax_regime'] ?? (store['vat_registered'] == true ? 'VAT_REGISTERED' : 'NON_VAT')}';
    _posViewMode = '${store['pos_view_mode'] ?? 'TOUCH_TILE'}';
    _themeSeedKey = '${store['theme_seed_key'] ?? 'EMERALD'}';
    _showProductImages =
        store['show_product_images'] != false &&
        store['show_product_images'] != 0;
    _printerEnabled =
        store['printer_enabled'] == true || store['printer_enabled'] == 1;
    _openDrawerOnCash =
        store['open_drawer_on_cash'] == true ||
        store['open_drawer_on_cash'] == 1;
    _printerTransport = '${store['printer_transport'] ?? 'NONE'}';
    _printerPaperMm = store['printer_paper_mm'] == 80 ? 80 : 58;
    _drawerKickPin = store['drawer_kick_pin'] == 5 ? 5 : 2;
    _loadLicenseState();
  }

  Future<void> _loadLicenseState() async {
    try {
      if (!await widget.database.isStandaloneMode()) {
        final cloudEntitlements = await widget.database.cloudEntitlements();
        final subscription = await widget.database.appData('subscription');
        final products = await widget.database.products();
        if (!mounted) return;
        setState(() {
          _cloudEntitlements = cloudEntitlements;
          _billingStatus = '${subscription?['status'] ?? 'Unknown'}';
          _licenseStatus = '${cloudEntitlements.planName} plan';
          _activeSkuCount = products
              .where((product) => product['is_active'] != false)
              .length;
          _licensee = null;
          _licenseExpiresAt = null;
          _licenseError = null;
        });
        return;
      }
      final storeUuid = await widget.database.storeUuid();
      final identity = await widget.database.licenseIdentity();
      final entitlements = await widget.database.currentEntitlements();
      final products = await widget.database.products();
      final result = identity['license_token'] == null
          ? LicenseVerificationResult.free()
          : await widget.database.verifyLicense();
      if (!mounted) return;
      setState(() {
        _storeUuid = storeUuid;
        _entitlements = entitlements;
        _licenseStatus = result.isPro ? 'PRO PLAN — ACTIVE' : 'FREE PLAN';
        _licensee = result.licensee;
        _licenseExpiresAt = result.expiresAt;
        _activeSkuCount = products
            .where((product) => product['is_active'] != false)
            .length;
        if (!result.isPro &&
            result.errorMessage != null &&
            identity['license_token'] != null) {
          _licenseError = result.errorMessage;
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(
        () => _licenseError = 'License status could not be loaded: $error',
      );
    }
  }

  Future<void> _activateLicense() async {
    if (_activatingLicense) return;
    final token = _licenseKey.text.trim();
    if (token.isEmpty) {
      setState(() => _licenseError = 'Paste a CA-POS license key first.');
      return;
    }
    setState(() {
      _activatingLicense = true;
      _licenseError = null;
    });
    try {
      final result = await widget.database.activateLicense(token);
      if (!mounted) return;
      if (!result.isPro) {
        setState(
          () => _licenseError =
              result.errorMessage ?? 'This license key could not be activated.',
        );
        return;
      }
      setState(() {
        _entitlements = const StoreEntitlements.pro();
        _licenseStatus = 'PRO PLAN — ACTIVE';
        _licensee = result.licensee;
        _licenseExpiresAt = result.expiresAt;
        _licenseKey.clear();
        _licenseError = null;
      });
      await widget.onSaved();
    } catch (error) {
      if (!mounted) return;
      setState(() => _licenseError = 'License activation failed: $error');
    } finally {
      if (mounted) setState(() => _activatingLicense = false);
    }
  }

  Future<void> _removeLicense() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove license?'),
        content: const Text(
          'This store will return to the FREE plan. Existing data remains available.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove License'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    await widget.database.removeLicense();
    if (!mounted) return;
    setState(() {
      _entitlements = const StoreEntitlements.free();
      _licenseStatus = 'FREE PLAN';
      _licensee = null;
      _licenseExpiresAt = null;
      _licenseError = null;
      _error = null;
    });
    await widget.onSaved();
  }

  @override
  void dispose() {
    _storeName.dispose();
    _address.dispose();
    _contact.dispose();
    _tin.dispose();
    _header.dispose();
    _footer.dispose();
    _prefix.dispose();
    _vatRate.dispose();
    _discountPinThreshold.dispose();
    _loyaltySpend.dispose();
    _loyaltyRedeemValue.dispose();
    _printerTarget.dispose();
    _printerFooter.dispose();
    _licenseKey.dispose();
    super.dispose();
  }

  bool get _isOwner => widget.standalone || widget.userRole == 'tenant_admin';

  bool get _hasProEntitlements =>
      widget.standalone ? _entitlements.isPro : _cloudEntitlements.isPremium;

  bool get _canUploadBranding => widget.standalone
      ? _entitlements.canUploadBranding
      : _cloudEntitlements.hasFeature('premium_themes');

  bool get _canEditWorkspace => widget.standalone || widget.online;

  Widget _roleRestrictedWorkspaceEditor(Widget child) => AbsorbPointer(
    absorbing: !_isOwner,
    child: Opacity(opacity: _isOwner ? 1 : 0.55, child: child),
  );

  bool _paymentMethodEnabled(String method) {
    final value = _paymentConfig[method];
    return value is Map ? value['enabled'] == true : method == 'cash';
  }

  Future<void> _saveDeviceSettings() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.database.saveDeviceSettings(
        settings: {
          'pos_view_mode': _posViewMode,
          'theme_seed_key': _themeSeedKey,
          'show_product_images': _showProductImages,
          'printer_enabled': _printerEnabled,
          'printer_transport': _printerTransport,
          'printer_target': _printerTarget.text.trim(),
          'printer_paper_mm': _printerPaperMm,
          'open_drawer_on_cash': _openDrawerOnCash,
          'drawer_kick_pin': _drawerKickPin,
          'receipt_footer_text': _printerFooter.text,
        },
      );
      if (!mounted) return;
      await widget.onSaved();
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = 'Device settings could not be saved: $error');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveWorkspaceSettings() async {
    if (!_canEditWorkspace) {
      setState(() {
        _error = 'Workspace settings require an active internet connection.';
      });
      return;
    }

    final data = <String, dynamic>{
      'updated_at': widget.storeSettings['updated_at'],
      if (_isOwner) ...{
        'store_name': _storeName.text.trim(),
        'store_address': _address.text.trim(),
        'contact_number': _contact.text.trim(),
        'store_mode': _storeMode,
        'receipt_footer': _footer.text.trim(),
        'receipt_header_note': _header.text.trim(),
        'receipt_address': _address.text.trim(),
        'receipt_contact': _contact.text.trim(),
        'receipt_tin': _tin.text.trim(),
        'receipt_footer_note': _footer.text.trim(),
        'receipt_paper_width': _paperWidth,
        'payment_config': {
          for (final method in const ['cash', 'gcash', 'maya', 'bank_transfer'])
            method: {'enabled': _paymentMethodEnabled(method)},
        },
        'vat_registered': _taxRegime == 'VAT_REGISTERED',
        'vat_rate': double.tryParse(_vatRate.text) ?? 12,
      },
      'allow_negative_stock': _allowNegative,
      'require_pin_for_line_void': _requireVoidPin,
    };

    final workspaceVatRate = double.tryParse(_vatRate.text);
    if (_isOwner &&
        (_storeName.text.trim().isEmpty ||
            workspaceVatRate == null ||
            !workspaceVatRate.isFinite ||
            workspaceVatRate < 0 ||
            workspaceVatRate > 100 ||
            (_taxRegime == 'VAT_REGISTERED' && workspaceVatRate == 0))) {
      setState(() => _error = 'Enter a store name and valid VAT rate.');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
      _reloadRequired = false;
    });
    try {
      await widget.onSaveWorkspaceSettings(data);
      if (!mounted) return;
      await widget.onSaved();
    } on DioException catch (error) {
      if (!mounted) return;
      final isConflict = error.response?.statusCode == 409;
      setState(() {
        _reloadRequired = isConflict;
        _error = isConflict
            ? 'Workspace settings changed on the server. Reload the latest values before trying again.'
            : _serverErrorMessage(error);
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = 'Workspace settings could not be saved: $error');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _serverErrorMessage(DioException error) {
    final response = error.response?.data;
    if (response is Map) {
      final errors = response['errors'];
      if (errors is Map) {
        final messages = errors.values
            .whereType<List>()
            .expand((messages) => messages)
            .whereType<String>()
            .toList();
        if (messages.isNotEmpty) return messages.join(' ');
      }
      if (response['message'] is String) return response['message'] as String;
    }
    return 'Workspace settings could not be saved. Check your connection and try again.';
  }

  Future<void> _reloadWorkspaceSettings() async {
    await widget.onReload();
    if (mounted) setState(() => _reloadRequired = false);
  }

  Future<void> _saveStandaloneSettings() async {
    final rate = double.tryParse(_vatRate.text);
    final threshold = double.tryParse(_discountPinThreshold.text);
    final loyaltySpend = double.tryParse(_loyaltySpend.text);
    final loyaltyRedeemValue = double.tryParse(_loyaltyRedeemValue.text);
    final prefix = _prefix.text.trim();
    if (_storeName.text.trim().isEmpty ||
        rate == null ||
        !rate.isFinite ||
        rate < 0 ||
        rate > 100 ||
        threshold == null ||
        !threshold.isFinite ||
        threshold < 0 ||
        loyaltySpend == null ||
        !loyaltySpend.isFinite ||
        loyaltySpend <= 0 ||
        loyaltyRedeemValue == null ||
        !loyaltyRedeemValue.isFinite ||
        loyaltyRedeemValue <= 0 ||
        !RegExp(r'^[A-Za-z0-9]{1,10}$').hasMatch(prefix)) {
      setState(
        () => _error = 'Store name, VAT rate, discount threshold, or receipt prefix is invalid.',
      );
      return;
    }
    if ((_loyaltyEnabled && !_entitlements.canUseLoyaltyPoints) ||
        (_printerPaperMm == 80 && !_entitlements.canUse80mm) ||
        (_openDrawerOnCash && !_entitlements.canUseAutomaticDrawerKick)) {
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Upgrade to CA-POS Pro'),
          content: const Text(
            'Loyalty, 80mm thermal printing, and automatic drawer kicks require CA-POS Pro.',
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final receipt = <String, dynamic>{
        ...widget.receiptSettings,
        'store_name': _storeName.text.trim(),
        'receipt_address': _address.text.trim(),
        'receipt_contact': _contact.text.trim(),
        'tin': _tin.text.trim(),
        'receipt_header': _header.text.trim(),
        'receipt_footer_note': _footer.text.trim(),
        'receipt_prefix': prefix.toUpperCase(),
        'receipt_paper_width': _paperWidth,
      };
      final settings = <String, dynamic>{
        ...widget.storeSettings,
        'allow_negative_stock': _allowNegative,
        'require_pin_for_line_void': _requireVoidPin,
        'tax_regime': _taxRegime,
        'vat_registered': _taxRegime == 'VAT_REGISTERED',
        'vat_rate': rate,
        'store_mode': _storeMode,
        'manual_discount_pin_threshold': threshold,
        'loyalty_enabled': _loyaltyEnabled,
        'payment_config': {
          for (final method in const ['cash', 'gcash', 'maya', 'bank_transfer'])
            method: {'enabled': _paymentMethodEnabled(method)},
        },
        'loyalty_spend_centavos_per_point': (loyaltySpend * 100).round(),
        'loyalty_redeem_centavos_per_point': (loyaltyRedeemValue * 100).round(),
        'pos_view_mode': _posViewMode,
        'theme_seed_key': _themeSeedKey,
        'show_product_images': _showProductImages,
        'printer_enabled': _printerEnabled,
        'printer_transport': _printerTransport,
        'printer_target': _printerTarget.text.trim(),
        'printer_paper_mm': _printerPaperMm,
        'open_drawer_on_cash': _openDrawerOnCash,
        'drawer_kick_pin': _drawerKickPin,
        'receipt_footer_text': _printerFooter.text,
      };
      await widget.database.saveBackofficeSettings(
        storeSettings: settings,
        receiptSettings: receipt,
        localProfile: widget.localProfile,
      );
      if (!mounted) return;
      await widget.onSaved();
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = 'Settings could not be saved: $error');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _pickBrandingImage(String imageKey) async {
    if (!_canUploadBranding) {
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Upgrade to CA-POS Pro'),
          content: const Text(
            'Custom store logos and GCash/Maya QR images require CA-POS Pro.',
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      return;
    }
    try {
      final selection = await FilePicker.platform.pickFiles(
        type: FileType.image,
        withData: true,
      );
      if (!mounted || selection == null) return;
      final bytes = selection.files.single.bytes;
      if (bytes == null) {
        throw StateError('The selected image could not be read.');
      }
      await widget.database.saveBrandingImage(imageKey: imageKey, bytes: bytes);
      if (!mounted) return;
      await widget.onSaved();
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = 'Image could not be saved: $error');
    }
  }

  Future<void> _clearBrandingImage(String imageKey) async {
    if (!_canUploadBranding) {
      if (!mounted) return;
      setState(() {
        _error = 'Upgrade to CA-POS Pro to manage custom store branding. Existing images are retained.';
      });
      return;
    }
    try {
      await widget.database.saveBrandingImage(imageKey: imageKey);
      if (!mounted) return;
      await widget.onSaved();
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = 'Image could not be cleared: $error');
    }
  }

  Map<String, dynamic> get _currentPrinterSettings => {
    ...widget.storeSettings,
    'printer_enabled': _printerEnabled,
    'printer_transport': _printerTransport,
    'printer_target': _printerTarget.text.trim(),
    'printer_paper_mm': _printerPaperMm,
    'open_drawer_on_cash': _openDrawerOnCash,
    'drawer_kick_pin': _drawerKickPin,
    'receipt_footer_text': _printerFooter.text,
  };

  Future<void> _discoverPrinters() async {
    try {
      final devices = await widget.printController.discoverPrinters(
        _printerTransport,
      );
      if (!mounted) return;
      if (devices.isEmpty) {
        setState(() => _error = 'No paired or installed printers were found.');
        return;
      }
      final selected = await showDialog<PosPrinterDevice>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('Select printer'),
          children: [
            for (final device in devices)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, device),
                child: Text('${device.name} · ${device.target}'),
              ),
          ],
        ),
      );
      if (!mounted || selected == null) return;
      setState(() {
        _printerTarget.text = selected.target;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = 'Printer discovery failed: $error');
    }
  }

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
    children: [
      Text(
        widget.standalone
            ? 'Store settings'
            : 'Workspace settings · affects all branches',
        style: Theme.of(context).textTheme.titleLarge,
      ),
      if (!widget.standalone && !widget.online) ...[
        const SizedBox(height: 8),
        const Card(
          child: ListTile(
            leading: Icon(Icons.cloud_off_outlined),
            title: Text('Cloud settings are offline'),
            subtitle: Text(
              'You can review and edit these forms, but Store Details, Receipt, Payment, Business POS Mode, and shared POS controls will not be saved until you reconnect. Device and hardware preferences can still be saved locally.',
            ),
          ),
        ),
      ],
      if (!widget.standalone && !_isOwner) ...[
        const SizedBox(height: 8),
        const Text(
          'Managers can change negative-stock and line-void PIN controls. Other cloud workspace fields are shown for reference and require a tenant admin to save.',
        ),
      ],
      if (_showsArea(LocalBackofficeSettingsArea.store))
        _roleRestrictedWorkspaceEditor(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Store identity',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _storeName,
                decoration: const InputDecoration(labelText: 'Store name'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _address,
                decoration: const InputDecoration(labelText: 'Address'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _contact,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(labelText: 'Contact number'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _tin,
                decoration: const InputDecoration(labelText: 'TIN (optional)'),
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                initialValue: _storeMode,
                decoration: const InputDecoration(
                  labelText: 'Business POS mode',
                ),
                items: [
                  for (final entry in _storeModes.entries)
                    DropdownMenuItem(
                      value: entry.key,
                      child: Text(entry.value),
                    ),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => _storeMode = value);
                },
              ),
              const SizedBox(height: 18),
              Text(
                'Payment methods',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              for (final method in const [
                ('cash', 'Cash'),
                ('gcash', 'GCash'),
                ('maya', 'Maya'),
                ('bank_transfer', 'Bank transfer'),
              ])
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(method.$2),
                  value: _paymentMethodEnabled(method.$1),
                  onChanged: (value) => setState(() {
                    _paymentConfig[method.$1] = {'enabled': value};
                  }),
                ),
            ],
          ),
        ),
      if (_showsArea(LocalBackofficeSettingsArea.printerDevice)) ...[
        const SizedBox(height: 18),
        Text('This device', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 18),
        Text('License & Plan', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Chip(
                  label: Text(_licenseStatus),
                  backgroundColor: _hasProEntitlements
                      ? AppColors.successSoft
                      : AppColors.surface,
                ),
                if (!widget.standalone) ...[
                  const SizedBox(height: 8),
                  Text('Billing status: ${_billingStatus.toUpperCase()}'),
                  Text(
                    'Enabled modules: ${_cloudEntitlements.enabledModules.join(', ')}',
                  ),
                  Text(
                    'Available modules: ${_cloudEntitlements.availableModules.join(', ')}',
                  ),
                ] else ...[
                  const SizedBox(height: 8),
                  const Text('Store ID'),
                  SelectableText(
                    _storeUuid,
                    style: const TextStyle(fontFamily: 'monospace'),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _storeUuid.isEmpty
                        ? null
                        : () async {
                            final messenger = ScaffoldMessenger.of(context);
                            await Clipboard.setData(
                              ClipboardData(text: _storeUuid),
                            );
                            if (!mounted) return;
                            messenger.showSnackBar(
                              const SnackBar(content: Text('Store ID copied')),
                            );
                          },
                    icon: const Icon(Icons.copy),
                    label: const Text('Copy Store ID'),
                  ),
                  if (_licensee != null) Text('Licensee: $_licensee'),
                  Text(
                    _licenseExpiresAt == null
                        ? (_entitlements.isPro
                              ? 'Expiration: Lifetime'
                              : 'No active license')
                        : 'Expires: ${_licenseExpiresAt!.toLocal()}',
                  ),
                  Text(
                    _entitlements.isPro
                        ? '$_activeSkuCount SKUs (Unlimited)'
                        : '$_activeSkuCount / ${StoreEntitlements.freeActiveSkuLimit} SKUs',
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _licenseKey,
                    maxLines: 3,
                    onChanged: (_) {
                      if (_licenseError != null) {
                        setState(() => _licenseError = null);
                      }
                    },
                    decoration: const InputDecoration(
                      labelText: 'License Key',
                      hintText: 'CAPOS1...',
                    ),
                  ),
                  if (_licenseError != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        _licenseError!,
                        style: const TextStyle(color: AppColors.danger),
                      ),
                    ),
                  const SizedBox(height: 8),
                  FilledButton(
                    onPressed: _activatingLicense ? null : _activateLicense,
                    child: _activatingLicense
                        ? const Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                              SizedBox(width: 10),
                              Text('Activating...'),
                            ],
                          )
                        : const Text('Activate License'),
                  ),
                  if (_entitlements.isPro)
                    TextButton(
                      onPressed: _removeLicense,
                      child: const Text('Remove License'),
                    ),
                ],
              ],
            ),
          ),
        ),
      ],
      if (_showsArea(LocalBackofficeSettingsArea.store)) ...[
        const SizedBox(height: 18),
        Text(
          'Store logo and payment QR images',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        for (final item in const [
          ('store_logo', 'Store logo', 'store_logo_blob'),
          ('gcash_qr', 'Static GCash QR', 'gcash_qr_blob'),
          ('maya_qr', 'Static Maya QR', 'maya_qr_blob'),
        ])
          Card(
            child: ListTile(
              leading: widget.storeSettings[item.$3] is Uint8List
                  ? Image.memory(
                      widget.storeSettings[item.$3] as Uint8List,
                      width: 48,
                      height: 48,
                      fit: BoxFit.contain,
                    )
                  : const Icon(Icons.image_outlined),
              title: Text(item.$2),
              subtitle: const Text('Stored in this device database'),
              trailing: Wrap(
                children: [
                  IconButton(
                    tooltip: 'Upload ${item.$2}',
                    onPressed: () => _pickBrandingImage(item.$1),
                    icon: const Icon(Icons.upload_file),
                  ),
                  IconButton(
                    tooltip: 'Clear ${item.$2}',
                    onPressed: () => _clearBrandingImage(item.$1),
                    icon: const Icon(Icons.delete_outline),
                  ),
                ],
              ),
            ),
          ),
      ],
      if (_showsArea(LocalBackofficeSettingsArea.printerDevice)) ...[
        const SizedBox(height: 18),
        Text('POS appearance', style: Theme.of(context).textTheme.titleLarge),
        DropdownButtonFormField<String>(
          initialValue: _posViewMode,
          decoration: const InputDecoration(labelText: 'POS view mode'),
          items: const [
            DropdownMenuItem(value: 'TOUCH_TILE', child: Text('Touch-Tile')),
            DropdownMenuItem(value: 'SCAN_FIRST', child: Text('Scan-First')),
          ],
          onChanged: (value) {
            if (value != null) setState(() => _posViewMode = value);
          },
        ),
        DropdownButtonFormField<String>(
          initialValue: _themeSeedKey,
          decoration: const InputDecoration(labelText: 'Color theme'),
          items: const [
            DropdownMenuItem(value: 'EMERALD', child: Text('Tindahan Green')),
            DropdownMenuItem(value: 'OCEAN', child: Text('Deep Blue')),
            DropdownMenuItem(value: 'AMBER', child: Text('Warm Gold')),
            DropdownMenuItem(value: 'SLATE', child: Text('Classic Charcoal')),
          ],
          onChanged: (value) {
            if (value != null) setState(() => _themeSeedKey = value);
          },
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Show product images on POS tiles'),
          value: _showProductImages,
          onChanged: (value) => setState(() => _showProductImages = value),
        ),
        const SizedBox(height: 18),
        Text(
          'Printer & Cash Drawer',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        if (!_hasProEntitlements)
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(
              'FREE plan includes 58mm printing. 80mm paper and automatic cash drawer kick require CA-POS Pro.',
            ),
          ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Enable automatic thermal receipt printing'),
          value: _printerEnabled,
          onChanged: (value) => setState(() => _printerEnabled = value),
        ),
        DropdownButtonFormField<String>(
          initialValue: _printerTransport,
          decoration: const InputDecoration(labelText: 'Printer transport'),
          items: [
            const DropdownMenuItem(
              value: 'NONE',
              child: Text('Not configured'),
            ),
            if (!kIsWeb && Platform.isWindows)
              const DropdownMenuItem(
                value: 'WINDOWS_SPOOLER',
                child: Text('Windows Printer Spooler'),
              ),
            if (!kIsWeb && Platform.isAndroid)
              const DropdownMenuItem(
                value: 'ANDROID_BLUETOOTH',
                child: Text('Android Bluetooth'),
              ),
            if (_printerTransport != 'NONE' &&
                _printerTransport != 'WINDOWS_SPOOLER' &&
                _printerTransport != 'ANDROID_BLUETOOTH')
              DropdownMenuItem(
                value: _printerTransport,
                child: Text(_printerTransport),
              ),
          ],
          onChanged: (value) {
            if (value != null) {
              setState(() {
                _printerTransport = value;
                if (value == 'NONE') _printerTarget.clear();
              });
            }
          },
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _printerTarget,
                decoration: InputDecoration(
                  labelText: _printerTransport == 'ANDROID_BLUETOOTH'
                      ? 'Paired Bluetooth printer MAC'
                      : 'Windows printer queue name',
                ),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              onPressed: _printerTransport == 'NONE' ? null : _discoverPrinters,
              icon: const Icon(Icons.search),
              label: const Text('Discover'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<int>(
          initialValue: _printerPaperMm,
          decoration: const InputDecoration(labelText: 'Thermal paper width'),
          items: const [
            DropdownMenuItem(value: 58, child: Text('58mm · 32 columns')),
            DropdownMenuItem(value: 80, child: Text('80mm · 48 columns')),
          ],
          onChanged: (value) {
            if (value != null) setState(() => _printerPaperMm = value);
          },
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _printerFooter,
          maxLines: 2,
          decoration: const InputDecoration(
            labelText: 'Thermal receipt footer',
          ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Open cash drawer on cash sale'),
          value: _openDrawerOnCash,
          onChanged: (value) => setState(() => _openDrawerOnCash = value),
        ),
        if (_openDrawerOnCash)
          DropdownButtonFormField<int>(
            initialValue: _drawerKickPin,
            decoration: const InputDecoration(
              labelText: 'Cash drawer kick pin',
            ),
            items: const [
              DropdownMenuItem(value: 2, child: Text('Pin 2')),
              DropdownMenuItem(value: 5, child: Text('Pin 5')),
            ],
            onChanged: (value) {
              if (value != null) setState(() => _drawerKickPin = value);
            },
          ),
        const SizedBox(height: 8),
        ThermalPrintButton(
          label: 'Test Print',
          onPrint: () => widget.printController.printTest(
            storeName: _storeName.text.trim(),
            printerSettings: _currentPrinterSettings,
          ),
        ),
        const SizedBox(height: 8),
        ThermalPrintButton(
          label: 'Test Drawer Kick',
          icon: Icons.point_of_sale,
          onPrint: () =>
              widget.printController.sendDrawerKick(_currentPrinterSettings),
        ),
      ],
      if (_showsArea(LocalBackofficeSettingsArea.posSecurity)) ...[
        const SizedBox(height: 18),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('POS controls', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Allow negative stock'),
              value: _allowNegative,
              onChanged: (value) => setState(() => _allowNegative = value),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Require Owner / Manager PIN for line voids'),
              value: _requireVoidPin,
              onChanged: (value) => setState(() => _requireVoidPin = value),
            ),
          ],
        ),
      ],
      if (_showsArea(LocalBackofficeSettingsArea.taxReceipt))
        _roleRestrictedWorkspaceEditor(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 18),
              Text(
                'Tax settings',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                initialValue: _taxRegime == 'VAT_REGISTERED'
                    ? 'VAT_REGISTERED'
                    : 'NON_VAT',
                decoration: const InputDecoration(
                  labelText: 'Business tax regime',
                ),
                items: const [
                  DropdownMenuItem(
                    value: 'VAT_REGISTERED',
                    child: Text('VAT Registered'),
                  ),
                  DropdownMenuItem(value: 'NON_VAT', child: Text('Non-VAT')),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => _taxRegime = value);
                },
              ),
              const SizedBox(height: 6),
              Text(
                _taxRegime == 'VAT_REGISTERED'
                    ? 'VAT is extracted from VAT-inclusive item prices. Eligible SC/PWD items are VAT-exempt and discounted.'
                    : 'No VAT is added to receipt totals.',
                style: const TextStyle(color: AppColors.inkSecondary),
              ),
              if (_taxRegime == 'VAT_REGISTERED') ...[
                const SizedBox(height: 8),
                TextField(
                  controller: _vatRate,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'VAT rate (0–100)',
                  ),
                ),
              ],
            ],
          ),
        ),
      if (_showsArea(LocalBackofficeSettingsArea.posSecurity) &&
          widget.standalone) ...[
        const SizedBox(height: 8),
        TextField(
          controller: _discountPinThreshold,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(
            labelText: 'Manual discount PIN threshold (₱)',
            helperText: 'Owner/Manager PIN is required above this discount amount. Set 0 to require a PIN for every manual discount.',
          ),
        ),
        const SizedBox(height: 18),
        Text('Points loyalty', style: Theme.of(context).textTheme.titleLarge),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Enable points loyalty'),
          value: _loyaltyEnabled,
          onChanged: (value) => setState(() => _loyaltyEnabled = value),
        ),
        TextField(
          controller: _loyaltySpend,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(
            labelText: 'Spend (₱) to earn 1 point',
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _loyaltyRedeemValue,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(
            labelText: 'Redemption value per point (₱)',
          ),
        ),
      ],
      if (_showsArea(LocalBackofficeSettingsArea.taxReceipt)) ...[
        const SizedBox(height: 18),
        _roleRestrictedWorkspaceEditor(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Receipt rules',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _header,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Receipt header line(s)',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _footer,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Receipt footer message',
                ),
              ),
              if (widget.standalone) ...[
                const SizedBox(height: 8),
                TextField(
                  controller: _prefix,
                  decoration: const InputDecoration(
                    labelText: 'Receipt number prefix',
                  ),
                ),
              ],
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                initialValue: _paperWidth,
                decoration: const InputDecoration(
                  labelText: 'Default paper width',
                ),
                items: const [
                  DropdownMenuItem(value: '58mm', child: Text('58mm')),
                  DropdownMenuItem(value: '80mm', child: Text('80mm')),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => _paperWidth = value);
                },
              ),
            ],
          ),
        ),
      ],
      if (_error != null)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(_error!, style: const TextStyle(color: AppColors.danger)),
        ),
      if (_reloadRequired)
        TextButton.icon(
          onPressed: _reloadWorkspaceSettings,
          icon: const Icon(Icons.refresh),
          label: const Text('Reload latest workspace settings'),
        ),
      const SizedBox(height: 16),
      if (widget.standalone)
        FilledButton(
          onPressed: _saving ? null : _saveStandaloneSettings,
          child: _saving
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Save settings'),
        )
      else ...[
        FilledButton(
          onPressed: _saving || !_canEditWorkspace
              ? null
              : _saveWorkspaceSettings,
          child: _saving
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Save workspace settings'),
        ),
        const SizedBox(height: 8),
        OutlinedButton(
          onPressed: _saving ? null : _saveDeviceSettings,
          child: const Text('Save this device'),
        ),
      ],
    ],
  );
}
