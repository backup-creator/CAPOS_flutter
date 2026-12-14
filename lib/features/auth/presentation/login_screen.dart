import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../../core/network/mobile_api.dart';
import '../../../core/models/remote_store.dart';
import '../../../core/persistence/pos_database.dart';
import '../../../core/providers.dart';
import '../../../theme/app_theme.dart';
import 'local_store_screens.dart';
import 'remote_store_picker_screen.dart';

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({required this.onAuthenticated, this.notice, super.key});

  final VoidCallback onAuthenticated;
  final String? notice;

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _server = TextEditingController(text: MobileApi.defaultBaseUrl);
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _showServer = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _server.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final api = ref.read(posRemoteDataSourceProvider);
    final storage = ref.read(secureStorageProvider);
    try {
      await api.configureBaseUrl(_server.text);
      if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
        await WebViewCookieManager().clearCookies();
      }
      if (!mounted) return;
      final savedStoreUuid = await api.selectedStoreUuid();
      final response = await api.login(
        email: _email.text.trim(),
        password: _password.text,
        deviceName: 'android-register',
      );
      final token = response['token'];
      if (token is! String || token.isEmpty) {
        throw const FormatException(
          'The server did not return an access token.',
        );
      }
      await storage.write(key: 'sanctum_token', value: token);
      final stores = authorizedStoresFromLogin(response);
      await api.saveAuthorizedStores(stores);
      var selectedStoreUuid = resolveRemoteStoreSelection(
        stores,
        savedStoreUuid,
      );
      selectedStoreUuid ??= await _chooseRemoteStore(stores);
      if (!mounted || selectedStoreUuid == null) return;
      await api.selectStore(selectedStoreUuid);
      final bootstrap = await api.bootstrap(storeUuid: selectedStoreUuid);
      final PosDatabase database = await ref.read(posDatabaseProvider.future);
      await database.hydrate({
        ...bootstrap,
        'permissions': bootstrap['permissions'] is Map
            ? bootstrap['permissions']
            : response['permissions'] ?? const {},
      }, storeUuid: selectedStoreUuid);
      if (!context.mounted) return;
      FocusManager.instance.primaryFocus?.unfocus();
      setState(() => _busy = false);
      widget.onAuthenticated();
    } on DioException catch (error) {
      if (!context.mounted) return;
      if (error.requestOptions.extra['storeSelectionRequired'] == true) {
        try {
          final stores = await api.authorizedStores();
          final selectedStoreUuid = await _chooseRemoteStore(stores);
          if (!mounted || selectedStoreUuid == null) return;
          await api.selectStore(selectedStoreUuid);
          final bootstrap = await api.bootstrap(storeUuid: selectedStoreUuid);
          final database = await ref.read(posDatabaseProvider.future);
          await database.hydrate(bootstrap, storeUuid: selectedStoreUuid);
          if (!mounted) return;
          setState(() => _busy = false);
          widget.onAuthenticated();
          return;
        } catch (selectionError) {
          if (!mounted) return;
          setState(
            () => _error = 'Could not load the selected store: $selectionError',
          );
          return;
        }
      }
      final body = error.response?.data;
      final message = body is Map && body['message'] is String
          ? body['message'] as String
          : error.message ?? 'Unable to reach the server.';
      setState(() {
        _error = error.requestOptions.extra['authenticationExpired'] == true
            ? 'Your session expired. Please sign in again.'
            : message;
        if (error.requestOptions.extra['authenticationExpired'] == true) {
          _password.clear();
        }
      });
    } on FormatException catch (error) {
      if (!context.mounted) return;
      setState(() => _error = error.message);
    } catch (error) {
      if (!context.mounted) return;
      setState(() => _error = 'Login could not be completed: $error');
    } finally {
      if (mounted && _busy) setState(() => _busy = false);
    }
  }

  Future<String?> _chooseRemoteStore(List<AuthorizedRemoteStore> stores) async {
    if (stores.length == 1) return stores.single.uuid;
    return Navigator.of(context).push<String>(
      MaterialPageRoute<String>(
        builder: (_) => RemoteStorePickerScreen(stores: stores),
      ),
    );
  }

  Future<void> _setupStandaloneStore() async {
    try {
      final database = await ref.read(posDatabaseProvider.future);
      if (!mounted) return;
      final existingProfile = await database.localStoreProfile();
      if (!mounted) return;
      if (existingProfile != null) {
        if (await _unlockLocalStore(database, existingProfile)) {
          widget.onAuthenticated();
        }
        return;
      }

      final result = await Navigator.of(context).push<LocalStoreSetupResult>(
        MaterialPageRoute<LocalStoreSetupResult>(
          builder: (_) => LocalStoreSetupScreen(database: database),
        ),
      );
      if (!mounted || result == null) return;
      if (result == LocalStoreSetupResult.restored) {
        final profile = await database.localStoreProfile();
        if (!mounted) return;
        if (profile == null) {
          setState(() {
            _error =
                'The backup was restored, but its store profile is missing.';
          });
          return;
        }
        final storeName = '${profile['store_name'] ?? 'Local store'}';
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Restored $storeName')));
        if (!await _unlockLocalStore(database, profile)) return;
      }
      if (!mounted) return;
      FocusManager.instance.primaryFocus?.unfocus();
      widget.onAuthenticated();
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = 'Local store setup could not open: $error');
    }
  }

  Future<bool> _unlockLocalStore(
    PosDatabase database,
    Map<String, dynamic> profile,
  ) async {
    final unlocked = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (unlockContext) => LocalStoreUnlockScreen(
          database: database,
          storeName: '${profile['store_name'] ?? 'Local store'}',
          onUnlocked: () => Navigator.of(unlockContext).pop(true),
        ),
      ),
    );
    if (!mounted) return false;
    return unlocked == true;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Container(
                padding: const EdgeInsets.all(28),
                decoration: BoxDecoration(
                  color: AppColors.surface,
                  borderRadius: BorderRadius.circular(AppRadius.dialog),
                  border: Border.all(color: AppColors.border),
                ),
                child: Form(
                  key: _formKey,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Icon(
                        Icons.point_of_sale,
                        size: 52,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'CA POS',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.headlineMedium
                            ?.copyWith(fontWeight: FontWeight.w800),
                      ),
                      const Text(
                        'Sign in to your store',
                        textAlign: TextAlign.center,
                      ),
                      if (widget.notice != null) ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: AppColors.dangerSoft,
                            borderRadius: BorderRadius.circular(
                              AppRadius.control,
                            ),
                          ),
                          child: Text(
                            widget.notice!,
                            style: const TextStyle(color: AppColors.danger),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ],
                      const SizedBox(height: 28),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          onPressed: () =>
                              setState(() => _showServer = !_showServer),
                          icon: Icon(
                            _showServer ? Icons.expand_less : Icons.expand_more,
                          ),
                          label: const Text('Server URL'),
                        ),
                      ),
                      if (_showServer) ...[
                        TextFormField(
                          controller: _server,
                          keyboardType: TextInputType.url,
                          decoration: const InputDecoration(
                            labelText: 'Server URL',
                            hintText:
                                'https://candera.site or http://10.0.2.2:8000',
                          ),
                          validator: (value) {
                            final uri = Uri.tryParse(value?.trim() ?? '');
                            return uri != null &&
                                    uri.hasScheme &&
                                    uri.host.isNotEmpty
                                ? null
                                : 'Enter a valid server URL';
                          },
                        ),
                        const SizedBox(height: 12),
                      ],
                      TextFormField(
                        controller: _email,
                        keyboardType: TextInputType.emailAddress,
                        autofillHints: const [AutofillHints.username],
                        decoration: const InputDecoration(
                          labelText: 'Email',
                          prefixIcon: Icon(Icons.email_outlined),
                        ),
                        validator: (value) =>
                            value != null && value.contains('@')
                            ? null
                            : 'Enter a valid email',
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: _password,
                        obscureText: true,
                        autofillHints: const [AutofillHints.password],
                        decoration: const InputDecoration(
                          labelText: 'Password',
                          prefixIcon: Icon(Icons.lock_outline),
                        ),
                        validator: (value) => value != null && value.isNotEmpty
                            ? null
                            : 'Password is required',
                        onFieldSubmitted: (_) => _login(),
                      ),
                      if (_error != null) ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: AppColors.dangerSoft,
                            borderRadius: BorderRadius.circular(
                              AppRadius.control,
                            ),
                          ),
                          child: Text(
                            _error!,
                            style: const TextStyle(color: AppColors.danger),
                          ),
                        ),
                      ],
                      const SizedBox(height: 20),
                      FilledButton(
                        onPressed: _busy ? null : _login,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 52),
                        ),
                        child: _busy
                            ? const SizedBox(
                                height: 22,
                                width: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Text('Sign in'),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _setupStandaloneStore,
                        icon: const Icon(Icons.offline_bolt_outlined),
                        label: const Text('Set up a standalone store'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
