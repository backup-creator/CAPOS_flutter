import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/persistence/pos_database.dart';
import 'core/providers.dart';
import 'features/auth/presentation/login_screen.dart';
import 'features/auth/presentation/local_store_screens.dart';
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

  @override
  void initState() {
    super.initState();
    _restoreSession();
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
        try {
          await database.hydrate(await api.bootstrap());
        } on DioException {
          sessionExists = await database.appData('tenant') != null;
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
