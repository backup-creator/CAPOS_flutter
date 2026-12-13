import 'dart:async';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/persistence/pos_database.dart';
import 'core/providers.dart';
import 'features/auth/presentation/login_screen.dart';
import 'features/auth/presentation/local_store_screens.dart';
import 'features/auth/presentation/remote_store_picker_screen.dart';
import 'core/models/remote_store.dart';
import 'features/pos/presentation/home_screen.dart';
import 'theme/app_theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  initializePosDatabaseFactory();
  runApp(const ProviderScope(child: PosApp()));
}

class PosApp extends ConsumerWidget {
  const PosApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return MaterialApp(
      title: 'CA POS',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightFor(ref.watch(themeSeedKeyProvider)),
      home: const _SessionGate(),
    );
  }
}

class _SessionGate extends ConsumerStatefulWidget {
  const _SessionGate();

  @override
  ConsumerState<_SessionGate> createState() => _SessionGateState();
}

class _SessionGateState extends ConsumerState<_SessionGate> {
  bool _checkingSession = true;
  bool _authenticated = false;
  String? _restoreError;
  PosDatabase? _database;
  Map<String, dynamic>? _localProfile;
  String? _logoutWarning;
  bool _storePickerRequired = false;
  List<AuthorizedRemoteStore> _authorizedStores = [];
  String? _storePickerNotice;
  StreamSubscription<void>? _authenticationSubscription;

  @override
  void initState() {
    super.initState();
    _authenticationSubscription = ref
        .read(posRemoteDataSourceProvider)
        .authenticationExpired
        .listen((_) => _onAuthenticationExpired());
    _restoreSession();
  }

  @override
  void dispose() {
    _authenticationSubscription?.cancel();
    super.dispose();
  }

  void _onAuthenticationExpired() {
    if (!mounted) return;
    setState(() {
      _authenticated = false;
      _checkingSession = false;
      _localProfile = null;
      _restoreError = null;
      _storePickerRequired = false;
      _storePickerNotice = null;
      _logoutWarning = 'Your session expired. Please sign in again.';
    });
  }

  Future<void> _restoreSession() async {
    try {
      final api = ref.read(posRemoteDataSourceProvider);
      final storage = ref.read(secureStorageProvider);
      final savedUrl = await storage.read(key: 'server_url');
      if (!mounted) return;
      if (savedUrl != null) await api.configureBaseUrl(savedUrl);
      if (!mounted) return;
      final token = await storage.read(key: 'sanctum_token');
      if (!mounted) return;
      final database = await ref.read(posDatabaseProvider.future);
      if (!mounted) return;
      final savedPreferences = await database.storeSettings();
      if (!mounted) return;
      ref.read(themeSeedKeyProvider.notifier).state =
          '${savedPreferences?['theme_seed_key'] ?? 'EMERALD'}';
      var sessionExists = token != null && token.isNotEmpty;
      if (sessionExists) {
        final stores = await api.authorizedStores();
        final selectedStoreUuid = resolveRemoteStoreSelection(
          stores,
          await api.selectedStoreUuid(),
        );
        if (selectedStoreUuid == null) {
          sessionExists = false;
          if (stores.length > 1) {
            if (!mounted) return;
            setState(() {
              _database = database;
              _authorizedStores = stores;
              _storePickerRequired = true;
              _checkingSession = false;
            });
            return;
          }
        } else {
          await api.selectStore(selectedStoreUuid);
          try {
            await database.hydrate(
              await api.bootstrap(storeUuid: selectedStoreUuid),
              storeUuid: selectedStoreUuid,
            );
          } on DioException catch (error) {
            if (error.requestOptions.extra['authenticationExpired'] == true) {
              _onAuthenticationExpired();
              return;
            }
            if (error.requestOptions.extra['storeSelectionRequired'] == true) {
              sessionExists = false;
              if (!mounted) return;
              setState(() {
                _database = database;
                _authorizedStores = stores;
                _storePickerRequired = stores.isNotEmpty;
                _storePickerNotice =
                    'That store is no longer authorized. Select a valid store.';
                _checkingSession = false;
              });
              return;
            }
            sessionExists = await database.appData('tenant') != null;
          }
        }
      }
      final localProfile = token == null || token.isEmpty
          ? await database.localStoreProfile()
          : null;
      if (!mounted) return;
      setState(() {
        _database = database;
        _localProfile = localProfile;
        _authenticated = sessionExists;
        _checkingSession = false;
        _restoreError = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _checkingSession = false;
        _restoreError = 'Could not restore the secure session: $error';
      });
    }
  }

  Future<void> _onRemoteStoreSelected(String storeUuid) async {
    if (_database == null) return;
    setState(() {
      _checkingSession = true;
      _storePickerRequired = false;
      _storePickerNotice = null;
    });
    try {
      final api = ref.read(posRemoteDataSourceProvider);
      await api.selectStore(storeUuid);
      await _database!.hydrate(
        await api.bootstrap(storeUuid: storeUuid),
        storeUuid: storeUuid,
      );
      if (!mounted) return;
      setState(() {
        _authenticated = true;
        _checkingSession = false;
        _restoreError = null;
      });
    } on DioException catch (error) {
      if (!mounted) return;
      if (error.requestOptions.extra['authenticationExpired'] == true) {
        _onAuthenticationExpired();
        return;
      }
      setState(() {
        _checkingSession = false;
        _storePickerRequired =
            error.requestOptions.extra['storeSelectionRequired'] == true;
        if (_storePickerRequired) {
          _storePickerNotice =
              'That store is no longer authorized. Select a valid store.';
        } else {
          _restoreError = 'Could not load the selected store: ${error.message}';
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _checkingSession = false;
        _storePickerRequired = true;
        _storePickerNotice = 'Could not load the selected store: $error';
      });
    }
  }

  void _onAuthenticated() {
    if (!mounted || _database == null) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _authenticated = true;
      _logoutWarning = null;
    });
    _refreshLocalProfile();
  }

  Future<void> _refreshLocalProfile() async {
    final database = _database;
    if (database == null) return;
    final profile = await database.localStoreProfile();
    if (!mounted) return;
    setState(() => _localProfile = profile);
  }

  void _onLoggedOut(String? warning) {
    if (!mounted) return;
    setState(() {
      _authenticated = false;
      _logoutWarning = warning;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_checkingSession) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_restoreError != null) {
      return Scaffold(
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(_restoreError!, textAlign: TextAlign.center),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: () {
                      setState(() {
                        _checkingSession = true;
                        _restoreError = null;
                      });
                      _restoreSession();
                    },
                    child: const Text('Retry'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    if (_storePickerRequired) {
      return RemoteStorePickerScreen(
        stores: _authorizedStores,
        onSelected: _onRemoteStoreSelected,
        notice: _storePickerNotice,
      );
    }
    if (_authenticated && _database != null) {
      return HomeScreen(database: _database!, onLoggedOut: _onLoggedOut);
    }
    if (_database != null && _localProfile != null) {
      return LocalStoreUnlockScreen(
        database: _database!,
        storeName: '${_localProfile!['store_name'] ?? 'Local store'}',
        onUnlocked: _onAuthenticated,
      );
    }
    return LoginScreen(
      onAuthenticated: _onAuthenticated,
      notice: _logoutWarning,
    );
  }
}
