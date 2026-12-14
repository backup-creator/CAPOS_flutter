import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../../core/accounting/accounting.dart' as accounting;
import '../../../core/models/remote_store.dart';
import '../../../core/network/mobile_api.dart';
import '../../../core/network/online_action_policy.dart';
import '../../../core/network/queued_sales_sync.dart';
import '../../../core/printing/pos_printer_transport.dart';
import '../../../core/persistence/pos_database.dart';
import '../../../core/providers.dart';
import '../../../core/security/offline_pin.dart';
import '../../../core/utils/sale_math.dart';
import '../../../backoffice/local_backoffice_screen.dart';
import '../../admin_portal/presentation/admin_pin_dialog.dart';
import '../../admin_portal/presentation/admin_webview_screen.dart';
import '../../auth/presentation/remote_store_picker_screen.dart';
import '../../operations/presentation/pin_pad_dialog.dart';
import '../../operations/presentation/shift_pin_amount_dialog.dart';
import '../../printing/presentation/thermal_print_button.dart';
import '../../receipts/presentation/receipt_screen.dart';
import 'dashboard_screen.dart';
import '../../../theme/app_theme.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({
    required this.database,
    required this.onLoggedOut,
    super.key,
  });

  final PosDatabase database;
  final ValueChanged<String?> onLoggedOut;

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

enum _CartExitChoice { stay, park, discard }

bool isManagerRole(String role) =>
    {'tenant_admin', 'owner', 'manager'}.contains(role.toLowerCase());

bool shouldShowWebAdminPortal({
  required bool standalone,
  required bool online,
  required String role,
}) => !standalone && online && isManagerRole(role);

class _HomeScreenState extends ConsumerState<HomeScreen> {
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _search = TextEditingController();
  final _loyaltySearch = TextEditingController();
  final _pointsSearch = TextEditingController();
  final _redeemPoints = TextEditingController();
  final _searchFocusNode = FocusNode();
  final _cart = <String, _CartLine>{};
  List<Map<String, dynamic>> _products = [];
  List<Map<String, dynamic>> _categories = [];
  List<Map<String, dynamic>> _staff = [];
  List<Map<String, dynamic>> _receipts = [];
  List<Map<String, dynamic>> _parkedOrders = [];
  Map<String, dynamic> _tenant = {};
  Map<String, dynamic> _backofficePermissions = {};
  Map<String, dynamic>? _localStoreProfile;
  Map<String, dynamic> _entitlements = {};
  Map<String, dynamic> _settings = {};
  Map<String, dynamic> _storeSettings = {
    'allow_negative_stock': true,
    'require_pin_for_line_void': false,
    'vat_registered': false,
    'vat_rate': 12.0,
    'tax_regime': 'NON_VAT',
    'manual_discount_pin_threshold': 0.0,
  };
  List<Map<String, dynamic>> _cartVoidLogs = [];
  double _cumulativeGrandTotal = 0;
  Map<String, dynamic>? _day;
  Map<String, dynamic>? _shift;
  Map<String, dynamic>? _loyaltyProgram;
  Map<String, dynamic>? _customer;
  List<Map<String, dynamic>> _customerMatches = [];
  Map<String, dynamic>? _pointsCustomer;
  List<Map<String, dynamic>> _pointsCustomerMatches = [];
  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;
  bool _online = false;
  bool _localMode = false;
  String? _remoteStoreUuid;
  List<AuthorizedRemoteStore> _authorizedRemoteStores = [];
  bool _showingStorePicker = false;
  bool _drawerOpen = false;
  bool _loading = true;
  bool _locked = false;
  bool _seniorPwd = false;
  bool _loyaltyRedeem = false;
  String? _scPwdId;
  String? _scPwdName;
  _DiscountSpec? _cartDiscount;
  Map<String, dynamic>? _discountAuthorization;
  bool _busy = false;
  String _posViewMode = 'TOUCH_TILE';
  bool _showProductImages = true;
  String? _error;
  String? _selectedCategory;
  String _orderType = 'take_out';
  String? _tableLabel;
  int _tab = 0;
  int _pending = 0;
  int _lowStockCount = 0;
  Map<String, dynamic> _subscription = {};
  String? _lastCloudRefresh;
  Future<bool>? _activeSalesSync;

  PosRemoteDataSource get _api => ref.read(posRemoteDataSourceProvider);
  PosDatabase get _db => widget.database;

  String get _archetype => '${_tenant['store_archetype'] ?? 'retail'}';
  String get _activeStoreName =>
      '${_storeSettings['store_name'] ?? _localStoreProfile?['store_name'] ?? _tenant['name'] ?? 'CA POS'}';
  String get _activeRole =>
      '${_shift?['cashier_role'] ?? _tenant['role'] ?? ''}'.toLowerCase();
  bool get _isManagerSession => isManagerRole(_activeRole);
  bool get _canOpenWebAdminPortal => shouldShowWebAdminPortal(
    standalone: _localMode,
    online: _online,
    role: _activeRole,
  );
  bool get _canSystemPop =>
      !_locked && (_drawerOpen || (_tab == 0 && _cart.isEmpty));

  bool get _hasLoyalty =>
      _moduleEnabled('loyalty') && _loyaltyProgram?['is_enabled'] == true;
  bool get _pointsLoyaltyEnabled => _storeSettings['loyalty_enabled'] == true;
  bool get _isRestaurant => _archetype == 'restaurant';
  bool get _isService => _archetype == 'service';
  bool get _isBulk => _archetype == 'weight_bulk';
  bool get _isPharmacy => _archetype == 'specialty_expiry';
  bool _moduleEnabled(String name) {
    final list = _entitlements['enabled_modules'];
    return list is List && list.contains(name);
  }

  bool _settingBool(String key, bool fallback) {
    final value = _storeSettings[key];
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) return value.toLowerCase() == 'true' || value == '1';
    return fallback;
  }

  bool _paymentMethodEnabled(String method) {
    final config = _storeSettings['payment_config'];
    if (config is! Map) return false;
    final value = config[method];
    if (value is bool) return value;
    if (value is Map) {
      final enabled = value['enabled'];
      if (enabled is bool) return enabled;
      if (enabled is num) return enabled != 0;
      if (enabled is String) return enabled.toLowerCase() == 'true';
    }
    return false;
  }

  bool get _allowNegativeStock => _settingBool('allow_negative_stock', true);
  bool get _requirePinForLineVoid =>
      _settingBool('require_pin_for_line_void', false);
  accounting.TaxRegime get _taxRegime {
    final value = '${_storeSettings['tax_regime'] ?? ''}'.toUpperCase();
    return switch (value) {
      'VAT_REGISTERED' => accounting.TaxRegime.vatRegistered,
      'PERCENTAGE_TAX' => accounting.TaxRegime.percentageTax,
      'NON_VAT' => accounting.TaxRegime.nonVat,
      _ =>
        _settingBool('vat_registered', false)
            ? accounting.TaxRegime.vatRegistered
            : accounting.TaxRegime.nonVat,
    };
  }

  bool get _vatRegistered => _taxRegime == accounting.TaxRegime.vatRegistered;
  int get _discountPinThresholdCentavos =>
      (_number(_storeSettings['manual_discount_pin_threshold'])
                  .clamp(0, double.infinity) *
              100)
          .round();
  bool get _canUseCameraScanner =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);
  double get _vatRate {
    final rate = _number(_storeSettings['vat_rate']);
    return rate > 0 ? rate : 12;
  }

  String get _businessDayId =>
      '${_day?['uuid'] ?? _day?['id'] ?? _day?['business_date'] ?? 'unassigned'}';

  @override
  void initState() {
    super.initState();
    _load();
    _connectivitySubscription = Connectivity().onConnectivityChanged.listen(
      (results) {
        final wasOnline = _online;
        final nowOnline = results.any(
          (result) => result != ConnectivityResult.none,
        );
        if (mounted) {
          setState(() => _online = nowOnline);
        }
        if (nowOnline && !wasOnline) {
          _syncOnReconnect();
        }
      },
      onError: (Object error) {
        if (mounted) {
          setState(() => _error = 'Connectivity monitor failed: $error');
        }
      },
    );
    Connectivity()
        .checkConnectivity()
        .then((results) {
          if (!mounted) {
            return;
          }
          setState(
            () => _online = results.any(
              (result) => result != ConnectivityResult.none,
            ),
          );
        })
        .catchError((Object error) {
          if (mounted) {
            setState(() => _error = 'Could not check connectivity: $error');
          }
        });
  }

  @override
  void dispose() {
    _connectivitySubscription?.cancel();
    _search.dispose();
    _loyaltySearch.dispose();
    _pointsSearch.dispose();
    _redeemPoints.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final localProfile = await _db.localStoreProfile();
      final remoteStoreUuid = localProfile == null
          ? await _api.selectedStoreUuid()
          : null;
      final authorizedRemoteStores = localProfile == null
          ? await _api.authorizedStores()
          : const <AuthorizedRemoteStore>[];
      final values = await Future.wait([
        _db.products(),
        _db.categories(),
        _db.staff(),
        _db.appData('tenant'),
        _db.appData('entitlements'),
        _db.appData('receipt_settings'),
        _db.businessDayForStore(remoteStoreUuid),
        _db.singleton('current_shift'),
        _db.singleton('loyalty_program'),
        _db.receipts(),
        _db.pendingCount(),
        _db.storeSettings(),
        _db.appData('cumulative_grand_total'),
        _db.cartVoidLogs(),
        _db.parkedOrders(),
        _db.lowStockProducts(),
        _db.appData('last_bootstrap_at'),
        _db.appData('subscription'),
        _db.appData('permissions'),
      ]);
      if (!mounted) return;
      final storeSettings = values[11] as Map<String, dynamic>?;
      ref.read(themeSeedKeyProvider.notifier).state =
          '${storeSettings?['theme_seed_key'] ?? 'EMERALD'}';
      setState(() {
        _products = values[0] as List<Map<String, dynamic>>;
        _categories = values[1] as List<Map<String, dynamic>>;
        _staff = values[2] as List<Map<String, dynamic>>;
        _tenant = (values[3] as Map<String, dynamic>?) ?? {};
        _localStoreProfile = localProfile;
        _entitlements = (values[4] as Map<String, dynamic>?) ?? {};
        _settings = (values[5] as Map<String, dynamic>?) ?? {};
        _day = values[6] as Map<String, dynamic>?;
        _shift = values[7] as Map<String, dynamic>?;
        _loyaltyProgram = values[8] as Map<String, dynamic>?;
        _receipts = values[9] as List<Map<String, dynamic>>;
        _pending = values[10] as int;
        _storeSettings = storeSettings ?? _storeSettings;
        _posViewMode = '${_storeSettings['pos_view_mode'] ?? 'TOUCH_TILE'}';
        _showProductImages = _settingBool('show_product_images', true);
        final cumulative = values[12] as Map<String, dynamic>?;
        _cumulativeGrandTotal = _number(cumulative?['value']);
        _cartVoidLogs = values[13] as List<Map<String, dynamic>>;
        _parkedOrders = values[14] as List<Map<String, dynamic>>;
        _lowStockCount = (values[15] as List<Map<String, dynamic>>).length;
        final lastBootstrap = values[16] as Map<String, dynamic>?;
        _lastCloudRefresh = lastBootstrap?['value']?.toString();
        _subscription =
            (values[17] as Map<String, dynamic>?) ?? <String, dynamic>{};
        _backofficePermissions =
            (values[18] as Map<String, dynamic>?) ?? <String, dynamic>{};
        _localMode = localProfile != null;
        _remoteStoreUuid = remoteStoreUuid;
        _authorizedRemoteStores = authorizedRemoteStores;
        _locked = _day == null || _shift == null;
        _loading = false;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'Unable to load saved POS data: $error';
        });
      }
    }
  }

  Future<void> _refresh() async {
    await _load();
  }

  Future<void> _refreshRemoteBootstrap({String? storeUuid}) async {
    final selectedStoreUuid = storeUuid ?? await _api.selectedStoreUuid();
    if (selectedStoreUuid == null || selectedStoreUuid.isEmpty) {
      throw StateError(
        'Select an authorized store before refreshing POS data.',
      );
    }
    await _db.hydrate(
      await _api.bootstrap(storeUuid: selectedStoreUuid),
      storeUuid: selectedStoreUuid,
    );
  }

  Future<void> _switchRemoteStore() async {
    if (_localMode || _authorizedRemoteStores.length < 2) return;
    final pendingSales = await _db.pendingSales();
    if (!mounted) return;
    if (pendingSales.isNotEmpty) {
      final syncFirst = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Sync sales before switching stores'),
          content: Text(
            'You have ${pendingSales.length} unsynced sale(s). Sync them before switching branches.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Not now'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Sync sales'),
            ),
          ],
        ),
      );
      if (!mounted || syncFirst != true) return;
      final synced = await _syncPending(force: true);
      if (!mounted) return;
      final pendingCount = await _db.pendingCount();
      if (!mounted) return;
      if (!synced || pendingCount > 0) {
        _message('Pending sales must sync before switching stores.');
        return;
      }
    }
    if (_shift != null) {
      _message('Close the active shift before switching stores.');
      return;
    }
    final selectedStoreUuid = await Navigator.of(context).push<String>(
      MaterialPageRoute<String>(
        builder: (_) => RemoteStorePickerScreen(
          stores: _authorizedRemoteStores,
          selectedUuid: _remoteStoreUuid,
          allowCancel: true,
        ),
      ),
    );
    if (!mounted ||
        selectedStoreUuid == null ||
        selectedStoreUuid == _remoteStoreUuid) {
      return;
    }
    if (_cart.isNotEmpty) {
      final discardCart = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Switch stores?'),
          content: const Text(
            'Switching stores will clear the current cart. Continue?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Switch store'),
            ),
          ],
        ),
      );
      if (!mounted || discardCart != true) return;
    }
    try {
      await _api.selectStore(selectedStoreUuid);
      await _refreshRemoteBootstrap(storeUuid: selectedStoreUuid);
      if (!mounted) return;
      _cart.clear();
      await _refresh();
    } on DioException catch (error) {
      if (mounted) _message(_serverMessage(error));
    } catch (error) {
      if (mounted) _message('Could not switch stores: $error');
    }
  }

  Future<void> _promptForValidStore() async {
    if (_showingStorePicker || !mounted) return;
    _showingStorePicker = true;
    try {
      if (_shift != null) {
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Store authorization changed'),
            content: const Text(
              'The selected store is no longer authorized. Close the active shift before selecting another store.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('OK'),
              ),
            ],
          ),
        );
        return;
      }
      final stores = await _api.authorizedStores();
      if (stores.isEmpty) {
        _message('No authorized stores are available. Sign in again.');
        return;
      }
      if (!mounted) return;
      final selectedStoreUuid = await Navigator.of(context).push<String>(
        MaterialPageRoute<String>(
          builder: (_) =>
              RemoteStorePickerScreen(stores: stores, allowCancel: true),
        ),
      );
      if (!mounted || selectedStoreUuid == null) return;
      await _api.selectStore(selectedStoreUuid);
      await _refreshRemoteBootstrap(storeUuid: selectedStoreUuid);
      if (!mounted) return;
      _cart.clear();
      await _refresh();
    } on DioException catch (error) {
      if (mounted) _message(_serverMessage(error));
    } catch (error) {
      if (mounted) _message('Could not select a store: $error');
    } finally {
      _showingStorePicker = false;
    }
  }

  Future<bool> _syncPending({bool force = false}) {
    if (_localMode) return Future<bool>.value(false);
    final activeSync = _activeSalesSync;
    if (activeSync != null) return activeSync;
    if ((!force && !_online) || _busy) return Future<bool>.value(false);
    final sync = _performPendingSync();
    _activeSalesSync = sync;
    return sync.whenComplete(() {
      if (identical(_activeSalesSync, sync)) _activeSalesSync = null;
    });
  }

  Future<bool> _performPendingSync() async {
    var startedSync = false;
    try {
      final pending = await _db.pendingSales();
      if (!context.mounted) return false;
      if (pending.isEmpty) return true;
      final hasVoids = pending.any((sale) => sale['status'] == 'voided');
      Map<String, dynamic>? syncAuthorizer;
      if (hasVoids) {
        final managerPin = await _requestPin('Manager PIN to sync sale voids');
        if (!context.mounted || managerPin == null) return false;
        final manager = await _verifyPin(managerPin, adminOnly: true);
        if (!context.mounted) return false;
        if (manager == null) {
          _message('Manager PIN not recognized; voids remain pending.');
          return false;
        }
        syncAuthorizer = manager;
      }
      setState(() => _busy = true);
      startedSync = true;
      final payload = pending.map((sale) {
        final request = Map<String, dynamic>.from(sale)
          ..remove('_queue_operation')
          ..remove('_server_synced_before_void');
        if (request['status'] == 'voided') {
          request['authorized_by_user_id'] =
              request['voided_by_user_id'] ?? syncAuthorizer?['id'];
          request['authorized_by_role'] =
              request['voided_by_user_role'] ?? syncAuthorizer?['role'];
          request['authorized_at'] = request['voided_at'];
          request['reason'] = request['void_reason'];
        }
        return request;
      }).toList();
      final response = await syncQueuedSales(
        database: _db,
        api: _api,
        sales: payload,
      );
      if (!context.mounted) return false;
      final errors = response['errors'];
      final pendingCount = await _db.pendingCount();
      if (!context.mounted) return false;
      if (errors is List && errors.isNotEmpty) {
        final firstError = errors.first;
        _message(
          firstError is Map
              ? '${firstError['message']}'
              : 'Some sales could not sync.',
        );
      } else if (pendingCount > 0) {
        _message('$pendingCount sales remain pending cloud confirmation.');
      } else {
        _message(
          '${response['sales'] is List ? (response['sales'] as List).length : 0} sales synced.',
        );
      }
      await _refresh();
      await _syncPendingLoyaltyPoints();
      return await _db.pendingCount() == 0;
    } on DioException catch (error) {
      if (!context.mounted) return false;
      _message(_salesSyncErrorMessage(error));
      return false;
    } catch (error) {
      if (!context.mounted) return false;
      _message('Pending sales sync failed: $error');
      return false;
    } finally {
      if (mounted && startedSync) setState(() => _busy = false);
    }
  }

  Future<void> _openAdminPortal(String target) async {
    if (!_canOpenWebAdminPortal) {
      _message('Web Admin Portal requires an authorized online Cloud session.');
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    try {
      final connectivity = await Connectivity().checkConnectivity();
      if (!mounted || !context.mounted) return;
      if (connectivity.every((result) => result == ConnectivityResult.none)) {
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Admin Portal unavailable offline'),
            content: const Text(
              'Admin Portal requires an internet connection. Offline POS continues working.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('OK'),
              ),
            ],
          ),
        );
        return;
      }

      final pin = await showAdminPinDialog(context);
      if (!mounted || !context.mounted || pin == null) return;

      final session = await _api.requestAdminBridgeUrl(
        pin: pin,
        target: target,
      );
      if (!mounted || !context.mounted) return;
      FocusManager.instance.primaryFocus?.unfocus();
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => AdminWebViewScreen(
            bridgeUrl: session.url,
            allowedOrigin: _api.serverOrigin,
            title: _adminTargetTitle(target),
          ),
        ),
      );
      if (!mounted) return;
      FocusManager.instance.primaryFocus?.unfocus();
      if (target == '/dashboard') {
        setState(() => _tab = 2);
        return;
      }
      await _refreshAfterAdminPortal();
    } on DioException catch (error) {
      if (!mounted) return;
      _message(_serverMessage(error));
    } on FormatException catch (error) {
      if (!mounted) return;
      _message(error.message);
    } on ArgumentError catch (error) {
      if (!context.mounted) return;
      _message('$error');
    } catch (_) {
      if (!context.mounted) return;
      _message('Admin Portal could not be opened. Check your connection.');
    }
  }

  String _adminTargetTitle(String target) => switch (target) {
    '/products' => 'Products',
    '/inventory' => 'Inventory',
    '/sales' => 'Sales',
    '/reports' => 'Reports',
    '/settings' => 'Store Settings',
    _ => 'Dashboard',
  };

  Future<void> _refreshAfterAdminPortal() async {
    final salesFlushed = await _syncPending(force: true);
    if (!context.mounted) return;
    try {
      await _refreshRemoteBootstrap();
      if (!context.mounted) return;
      await _refresh();
      if (!context.mounted) return;
      final pendingCount = await _db.pendingCount();
      if (!context.mounted) return;
      _message(
        !salesFlushed && pendingCount > 0
            ? 'POS catalog & settings synced; offline sales remain pending.'
            : 'POS catalog & settings synced',
      );
    } on DioException catch (error) {
      if (!context.mounted) return;
      _message(
        'Admin Portal closed; POS refresh failed: ${_serverMessage(error)}',
      );
    } catch (error) {
      if (!context.mounted) return;
      _message('Admin Portal closed; POS refresh failed: $error');
    }
  }

  Future<void> _selectAdminTarget(
    BuildContext drawerContext,
    String target,
  ) async {
    final useLocalViews = _localMode || !_online;
    Navigator.of(drawerContext).pop();
    await Future<void>.delayed(Duration.zero);
    if (!mounted) return;
    if (target == '/dashboard') {
      setState(() => _tab = 2);
      return;
    }
    if (target == '/settings') {
      await _openLocalBackoffice(
        initialSection: LocalBackofficeSection.settings,
      );
      return;
    }
    if (useLocalViews) {
      switch (target) {
        case '/products':
          await _openLocalBackoffice(
            initialSection: LocalBackofficeSection.products,
          );
          return;
        case '/inventory':
          await _openLocalBackoffice(
            initialSection: LocalBackofficeSection.stockIn,
          );
          return;
        case '/sales':
          setState(() => _tab = 1);
          return;
        case '/settings':
          await _openLocalBackoffice(
            initialSection: LocalBackofficeSection.settings,
          );
          return;
        case '/reports':
          await _showLocalOperationsSummary();
          return;
      }
    }
    await _openAdminPortal(target);
  }

  Future<void> _openLocalBackoffice({
    LocalBackofficeSection initialSection = LocalBackofficeSection.products,
  }) async {
    FocusManager.instance.primaryFocus?.unfocus();
    await Future<void>.delayed(Duration.zero);
    if (!mounted) return;
    final pin = await _requestPin('Owner / Manager PIN for Store Backoffice');
    if (!mounted || pin == null) return;
    final manager = await _verifyPin(pin, adminOnly: true);
    if (!mounted) return;
    if (manager == null) {
      _message('Active Owner or Manager PIN not recognized.');
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => LocalBackofficeScreen(
          database: _db,
          printController: ref.read(posPrintControllerProvider),
          authorizedBy: manager,
          standalone: _localMode,
          online: _online,
          userRole: '${manager['role'] ?? ''}',
          permissions: _backofficePermissions,
          api: _api,
          onRefreshCloudBootstrap: _refreshRemoteBootstrap,
          storeName: _activeStoreName,
          onOpenAdminPortal: !_canOpenWebAdminPortal
              ? null
              : () => _openAdminPortal('/settings'),
          onSaveWorkspaceSettings: (settings) async {
            final connectivity = await Connectivity().checkConnectivity();
            if (_localMode ||
                !_online ||
                connectivity.every(
                  (result) => result == ConnectivityResult.none,
                )) {
              throw StateError(
                'Workspace settings require an active internet connection.',
              );
            }
            try {
              await _api.patchStoreSettings(settings);
            } on DioException catch (error) {
              if (error.response?.statusCode == 409) {
                await _refreshRemoteBootstrap();
              }
              rethrow;
            }
            await _refreshRemoteBootstrap();
          },
          onThemeChanged: (themeSeedKey) {
            ref.read(themeSeedKeyProvider.notifier).state = themeSeedKey;
          },
          onAdjustLoyaltyPoints: _syncPointsAdjustment,
          initialSection: initialSection,
        ),
      ),
    );
    if (!mounted) return;
    FocusManager.instance.primaryFocus?.unfocus();
    await _refresh();
  }

  Future<void> _showLocalOperationsSummary() async {
    final summary = await _localSummaryWithDrawer(
      shiftUuid: _shift?['uuid']?.toString(),
    );
    if (!mounted) return;
    if (_shift != null) {
      summary['opening_cash'] = _number(_shift?['opening_cash']);
    }
    final semantic =
        Theme.of(context).extension<PosSemanticColors>() ??
        PosSemanticColors.locked;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Local Day / Shift Summary'),
        content: SizedBox(
          width: double.infinity,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _localSummaryRow('Business day', '${summary['business_date']}'),
                _localSummaryRow(
                  'Active cashier',
                  '${_shift?['cashier_name'] ?? 'No active shift'}',
                ),
                _localSummaryRow(
                  'Gross sales',
                  _money(_number(summary['gross_sales'])),
                ),
                _localSummaryRow(
                  'Net sales',
                  _money(_number(summary['net_sales'])),
                  prominent: true,
                ),
                _localSummaryRow(
                  'Voided sales',
                  '${summary['voided_count']} · ${_money(_number(summary['voided_sales_total']))}',
                ),
                _localSummaryRow(
                  'Transactions',
                  '${summary['transactions_count']}',
                ),
                _localSummaryRow(
                  'Cash sales',
                  _money(_number(summary['cash_total'])),
                ),
                _localSummaryRow(
                  'Expected cash',
                  _money(_number(summary['expected_cash_total'])),
                ),
                _localSummaryRow(
                  _shift == null
                      ? 'Actual cash counted'
                      : 'Expected cash on hand',
                  _money(_number(summary['actual_cash_total'])),
                ),
                _localSummaryRow(
                  'Cash variance',
                  _money(_number(summary['cash_variance_total'])),
                  valueColor: _number(summary['cash_variance_total']) < 0
                      ? semantic.danger
                      : semantic.positive,
                ),
                if (_shift != null)
                  _localSummaryRow(
                    'Opening float',
                    _money(_number(summary['opening_cash'])),
                  ),
                _localSummaryRow(
                  'Cumulative total',
                  _money(_number(summary['cumulative_grand_total'])),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Widget _localSummaryRow(
    String label,
    String value, {
    bool prominent = false,
    Color? valueColor,
  }) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: const TextStyle(color: AppColors.inkSecondary),
          ),
        ),
        Text(
          value,
          textAlign: TextAlign.end,
          style: (prominent ? AppTextStyles.total : AppTextStyles.price)
              .copyWith(color: valueColor),
        ),
      ],
    ),
  );

  Map<String, dynamic> _readingMap(dynamic value) =>
      value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};

  double _readingAmount(
    List<Map<String, dynamic>> sources,
    List<String> keys, {
    List<String> centavoKeys = const [],
  }) {
    for (final source in sources) {
      for (final key in keys) {
        final value = source[key];
        if (value != null) return _number(value);
      }
    }
    for (final source in sources) {
      for (final key in centavoKeys) {
        final value = source[key];
        if (value != null) return _number(value) / 100;
      }
    }
    return 0;
  }

  String _readingValue(List<Map<String, dynamic>> sources, List<String> keys) {
    for (final source in sources) {
      for (final key in keys) {
        final value = source[key];
        if (value != null && '$value'.trim().isNotEmpty) return '$value';
      }
    }
    return '—';
  }

  Widget _readingSectionTitle(String title) => Padding(
    padding: const EdgeInsets.only(top: 12, bottom: 4),
    child: Align(
      alignment: Alignment.centerLeft,
      child: Text(
        title,
        style: Theme.of(context).textTheme.titleSmall
            ?.copyWith(fontWeight: FontWeight.w700),
      ),
    ),
  );

  Widget _zReadingPreview(Map<String, dynamic> raw) {
    final day = _readingMap(raw['business_day']);
    final totals = _readingMap(day['live_totals']);
    final sources = [totals, day, raw];
    final variance = _readingAmount(
      sources,
      ['cash_variance_total', 'variance'],
      centavoKeys: ['varianceCentavos', 'varianceCents'],
    );
    final date = _readingValue(sources, ['business_date']);
    final readingNumber = _readingValue(sources, ['z_reading_number']);
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: 520,
        maxHeight: MediaQuery.sizeOf(context).height * 0.62,
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Business day · $date',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            if (readingNumber != '—')
              Text(
                'Z-Reading #$readingNumber',
                style: const TextStyle(color: AppColors.inkSecondary),
              ),
            _readingSectionTitle('Sales'),
            _localSummaryRow(
              'Transactions',
              _readingValue(sources, ['transactions_count']),
            ),
            _localSummaryRow(
              'Gross sales',
              _money(_readingAmount(sources, ['gross_sales'])),
            ),
            _localSummaryRow(
              'Discounts',
              _money(_readingAmount(sources, ['discounts_total'])),
            ),
            _localSummaryRow(
              'Net sales',
              _money(_readingAmount(sources, ['net_sales'])),
              prominent: true,
            ),
            _localSummaryRow(
              'Voided sales',
              '${_readingValue(sources, ['voided_count'])} · ${_money(_readingAmount(sources, ['voided_sales_total']))}',
            ),
            _localSummaryRow(
              'Cart voids',
              '${_readingValue(sources, ['cart_void_count'])} · ${_money(_readingAmount(sources, ['cart_void_total']))}',
            ),
            _readingSectionTitle('Tender totals'),
            _localSummaryRow(
              'Cash',
              _money(_readingAmount(sources, ['cash_total'])),
            ),
            _localSummaryRow(
              'GCash',
              _money(_readingAmount(sources, ['gcash_total'])),
            ),
            _localSummaryRow(
              'Maya',
              _money(_readingAmount(sources, ['maya_total'])),
            ),
            _readingSectionTitle('Cash reconciliation'),
            _localSummaryRow(
              'Expected cash',
              _money(_readingAmount(sources, ['expected_cash_total'])),
            ),
            _localSummaryRow(
              'Actual cash',
              _money(_readingAmount(sources, ['actual_cash_total'])),
            ),
            _localSummaryRow(
              'Over / short',
              _money(variance),
              prominent: true,
              valueColor: variance < 0
                  ? PosSemanticColors.locked.danger
                  : variance > 0
                  ? PosSemanticColors.locked.warning
                  : PosSemanticColors.locked.positive,
            ),
            if (variance.abs() >= 0.01)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  variance < 0
                      ? 'Cash is short by ${_money(variance.abs())}. Review before closing.'
                      : 'Cash is over by ${_money(variance)}. Review before closing.',
                  style: TextStyle(
                    color: variance < 0
                        ? PosSemanticColors.locked.danger
                        : PosSemanticColors.locked.warning,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            _readingSectionTitle('Tax summary'),
            _localSummaryRow(
              'Tax regime',
              _readingValue(sources, ['tax_regime']),
            ),
            _localSummaryRow(
              'VATable sales',
              _money(_readingAmount(sources, ['taxable_sales_total'])),
            ),
            _localSummaryRow(
              'VAT amount',
              _money(_readingAmount(sources, ['vat_amount_total'])),
            ),
            _localSummaryRow(
              'VAT-exempt sales',
              _money(_readingAmount(sources, ['vat_exempt_sales_total'])),
            ),
            _localSummaryRow(
              'Cumulative total',
              _money(_readingAmount(sources, ['cumulative_grand_total'])),
            ),
            if (_readingValue(sources, ['first_receipt_no']) != '—')
              _localSummaryRow(
                'Receipt range',
                '${_readingValue(sources, ['first_receipt_no'])} – ${_readingValue(sources, ['last_receipt_no'])}',
              ),
            if (_readingValue(sources, ['accountant_review_required']) ==
                'true')
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  'Accountant review is recommended for this tax regime.',
                  style: TextStyle(color: AppColors.warning),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _xReadingPreview(Map<String, dynamic> reading) {
    final shift = _readingMap(reading['shift']);
    if (shift.isEmpty && _shift != null) shift.addAll(_shift!);
    final totals = _readingMap(reading['totals']);
    final sources = [totals, reading, shift];
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: 520,
        maxHeight: MediaQuery.sizeOf(context).height * 0.62,
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _localSummaryRow(
              'Shift',
              _readingValue(sources, ['uuid', 'shift_uuid']),
            ),
            _localSummaryRow(
              'Cashier',
              _readingValue(sources, ['cashier_name', 'cashier_id']),
            ),
            _localSummaryRow(
              'Opened',
              _readingValue(sources, ['opened_at', 'openedAt']),
            ),
            _localSummaryRow(
              'Generated at',
              _readingValue(sources, ['generated_at', 'generatedAt']),
            ),
            _readingSectionTitle('Sales'),
            _localSummaryRow(
              'Transactions',
              _readingValue(sources, ['transactions_count']),
            ),
            _localSummaryRow(
              'Cash sales',
              _money(
                _readingAmount(
                  sources,
                  ['cash_sales', 'cash_total', 'cashSalesIn'],
                  centavoKeys: ['cashSalesInCentavos'],
                ),
              ),
            ),
            _localSummaryRow(
              'GCash',
              _money(
                _readingAmount(
                  sources,
                  ['gcash_sales', 'gcash_total'],
                  centavoKeys: ['gcashCentavos'],
                ),
              ),
            ),
            _localSummaryRow(
              'Maya',
              _money(
                _readingAmount(
                  sources,
                  ['maya_sales', 'maya_total'],
                  centavoKeys: ['mayaCentavos'],
                ),
              ),
            ),
            _localSummaryRow(
              'Discounts',
              _money(_readingAmount(sources, ['discounts', 'discounts_total'])),
            ),
            _localSummaryRow(
              'Net sales',
              _money(_readingAmount(sources, ['net_sales'])),
              prominent: true,
            ),
            _readingSectionTitle('Cash reconciliation'),
            _localSummaryRow(
              'Opening float',
              _money(
                _readingAmount(
                  sources,
                  ['opening_float', 'opening_cash', 'openingFloat'],
                  centavoKeys: ['openingFloatCentavos'],
                ),
              ),
            ),
            _localSummaryRow(
              'Void cash out',
              _money(
                _readingAmount(
                  sources,
                  [],
                  centavoKeys: ['voidCashOutCentavos'],
                ),
              ),
            ),
            _localSummaryRow(
              'Refund cash out',
              _money(
                _readingAmount(
                  sources,
                  [],
                  centavoKeys: ['refundCashOutCentavos'],
                ),
              ),
            ),
            _localSummaryRow(
              'Petty cash in',
              _money(
                _readingAmount(
                  sources,
                  [],
                  centavoKeys: ['pettyCashInCentavos'],
                ),
              ),
            ),
            _localSummaryRow(
              'Petty cash out',
              _money(
                _readingAmount(
                  sources,
                  [],
                  centavoKeys: ['pettyCashOutCentavos'],
                ),
              ),
            ),
            _localSummaryRow(
              'Expected cash',
              _money(
                _readingAmount(
                  sources,
                  ['expected_cash', 'expected_cash_total', 'expectedCash'],
                  centavoKeys: ['expectedCashCentavos'],
                ),
              ),
            ),
            _localSummaryRow('Counted cash', 'Not counted · shift is open'),
          ],
        ),
      ),
    );
  }

  Future<void> _logout() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sign out?'),
        content: const Text('Sign out of this store on this device?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Sign out'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;

    String? warning;
    if (!_localMode) {
      try {
        await _api.post('auth/logout');
      } on DioException catch (error) {
        warning = 'Remote sign-out failed: ${_serverMessage(error)}';
      } catch (_) {
        warning = 'Remote sign-out failed. This device will still sign out.';
      }
    }
    if (!mounted) return;
    if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
      try {
        await WebViewCookieManager().clearCookies();
      } catch (_) {
        warning ??= 'Could not clear Admin Portal cookies on this device.';
      }
    }
    if (!context.mounted) return;
    try {
      await ref.read(secureStorageProvider).delete(key: 'sanctum_token');
    } catch (_) {
      warning ??= 'Could not clear the saved sign-in token on this device.';
    }
    if (!context.mounted) return;
    FocusManager.instance.primaryFocus?.unfocus();
    widget.onLoggedOut(warning);
  }

  Future<void> _syncOnReconnect() async {
    if (_localMode || await _db.localStoreProfile() != null) return;
    if (!context.mounted) return;
    await _syncPending();
    if (!context.mounted) return;
    try {
      await _refreshRemoteBootstrap();
      if (!context.mounted) return;
      final pendingSales = await _db.pendingSales();
      if (!context.mounted) return;
      for (final sale in pendingSales) {
        final quantities = <int, double>{};
        final items = sale['sale_items'];
        if (items is List) {
          for (final item in items.whereType<Map>()) {
            final id = item['product_id'];
            if (id is int) {
              quantities[id] =
                  (quantities[id] ?? 0) + _number(item['quantity']);
            }
          }
        }
        if (sale['status'] == 'voided') {
          if (sale['_server_synced_before_void'] == true) {
            await _db.restoreStock(quantities);
          }
        } else {
          await _db.deductStock(quantities);
        }
      }
      await _refresh();
    } on DioException catch (error) {
      _message(_serverMessage(error));
    }
  }

  String _serverMessage(DioException error) {
    if (error.requestOptions.extra['storeSelectionRequired'] == true) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _promptForValidStore();
      });
      return 'Store authorization changed. Select an authorized store.';
    }
    final body = error.response?.data;
    if (body is Map && body['message'] is String) {
      final message = body['message'] as String;
      final errors = body['errors'];
      if (errors is Map && errors.isNotEmpty) {
        final field = errors.entries.first;
        final detail = field.value is List && (field.value as List).isNotEmpty
            ? (field.value as List).first
            : field.value;
        return '$message (${field.key}: $detail)';
      }
      return message;
    }
    return error.message ?? 'The server request failed.';
  }

  void _message(String value) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(value)));
  }

  bool _requireOnlineAction() {
    if (canRunOnlineAction(online: _online, localMode: _localMode)) {
      return true;
    }
    _message(requiresInternetConnectionMessage);
    return false;
  }

  String? _batchSyncFailure(
    Map<String, dynamic> response, {
    required int requested,
    required String action,
  }) {
    final data = response['data'];
    if (data is! Map) {
      return 'The server did not confirm the $action.';
    }
    final summary = data['summary'];
    final results = data['results'];
    final resultRows = results is List
        ? results.whereType<Map>().toList()
        : const <Map>[];
    final rejected = resultRows.where((result) {
      final status = '${result['status'] ?? result['result'] ?? ''}'
          .toUpperCase();
      return result['success'] == false ||
          result['accepted'] == false ||
          result['error'] != null ||
          status.contains('REJECT') ||
          status.contains('FAILED') ||
          status.contains('ERROR');
    }).toList();
    if (rejected.isNotEmpty) {
      final detail = rejected.first['message'] ?? rejected.first['error'];
      return detail?.toString().trim().isNotEmpty == true
          ? '$action rejected: $detail'
          : 'The server rejected the $action.';
    }
    if (summary is Map) {
      final accepted =
          summary['accepted'] ??
          summary['accepted_count'] ??
          summary['synced'] ??
          summary['synced_count'];
      final rejectedCount =
          summary['rejected'] ??
          summary['rejected_count'] ??
          summary['failed'] ??
          summary['failed_count'];
      if (_number(rejectedCount) > 0) {
        return 'The server rejected the $action.';
      }
      if (_number(accepted) >= requested) return null;
    }
    if (resultRows.length >= requested) return null;
    return 'The server did not confirm the $action.';
  }

  String _salesSyncErrorMessage(DioException error) =>
      error.response?.statusCode == 429
      ? 'Daily API quota exceeded. Sales remain safely queued and will retry later.'
      : _serverMessage(error);

  Future<void> _syncPendingLoyaltyPoints() async {
    if (!canRunOnlineAction(online: _online, localMode: _localMode)) return;
    try {
      final pending = await _db.pendingLoyaltyPointTransactions();
      if (pending.isEmpty) return;
      final response = await _api.syncLoyaltyPoints(pending);
      final data = response['data'];
      final results = data is Map ? data['results'] : null;
      final rows = results is List ? results.whereType<Map>().toList() : [];
      final acceptedKeys = <String>{};
      for (var index = 0; index < rows.length; index++) {
        final row = rows[index];
        final status = '${row['status'] ?? row['result'] ?? ''}'.toUpperCase();
        final rejected =
            row['success'] == false ||
            row['accepted'] == false ||
            row['error'] != null ||
            status.contains('REJECT') ||
            status.contains('FAILED') ||
            status.contains('ERROR');
        if (rejected) continue;
        final eventKey =
            row['event_key'] ??
            row['client_event_key'] ??
            (index < pending.length ? pending[index]['event_key'] : null);
        if (eventKey != null) acceptedKeys.add('$eventKey');
      }
      final failure = _batchSyncFailure(
        response,
        requested: pending.length,
        action: 'loyalty point sync',
      );
      if (rows.isEmpty && failure == null) {
        acceptedKeys.addAll(
          pending.map((transaction) => '${transaction['event_key']}'),
        );
      }
      await _db.markLoyaltyPointTransactionsSynced(acceptedKeys);
      if (failure != null && mounted) _message(failure);
    } on DioException catch (error) {
      if (!mounted) return;
      _message(
        isNetworkFailure(error)
            ? requiresInternetConnectionMessage
            : _serverMessage(error),
      );
    } on StateError catch (error) {
      if (!mounted) return;
      _message(error.message);
    } on DatabaseException catch (error) {
      if (!mounted) return;
      _message('Pending loyalty points could not be loaded: $error');
    }
  }

  Future<Map<String, dynamic>?> _verifyPin(
    String pin, {
    bool adminOnly = false,
  }) async {
    final allowedRoles = adminOnly
        ? {'tenant_admin', 'owner', 'manager'}
        : null;
    for (final member in _staff) {
      final verifier = member['offline_verifier'];
      if (verifier is Map &&
          member['is_active'] != false &&
          verifier['salt'] is String &&
          verifier['hash'] is String &&
          (allowedRoles == null || allowedRoles.contains(member['role'])) &&
          verifyOfflinePin(
            pin: pin,
            salt: verifier['salt'] as String,
            expectedHash: verifier['hash'] as String,
          )) {
        return member;
      }
    }
    if (!_online) return null;
    try {
      final response = await _api.post('pin/verify', data: {'pin': pin});
      final matches = response['matches'];
      if (matches is List) {
        for (final row in matches.whereType<Map>()) {
          final user = row['user'];
          if (user is Map &&
              user['is_active'] != false &&
              (allowedRoles == null || allowedRoles.contains(user['role']))) {
            return Map<String, dynamic>.from(user);
          }
        }
      }
    } on DioException catch (error) {
      _message(_serverMessage(error));
    }
    return null;
  }

  Future<String?> _requestPin(String title) => showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (_) => PinPadDialog(title: title),
  );

  Future<void> _startDay() async {
    final pin = await _requestPin('Admin PIN to start business day');
    if (pin == null || !context.mounted) return;
    final member = await _verifyPin(pin, adminOnly: true);
    if (!context.mounted) return;
    if (member == null) {
      _message('PIN not recognized as an administrator or manager PIN.');
      return;
    }
    if (_localMode) {
      final now = DateTime.now();
      await _db.setSingleton('business_day', {
        'id': 1,
        'uuid': const Uuid().v4(),
        'business_date':
            '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}',
        'status': 'open',
        'opened_at': now.toIso8601String(),
        'opened_by': member['id'],
      });
      if (!context.mounted) return;
      await _refresh();
      return;
    }
    if (!_online) {
      _message('Starting a business day requires a server connection.');
      return;
    }
    try {
      final result = await _api.post(
        'business-day/start',
        data: {'pin': pin, 'notes': null},
      );
      if (!context.mounted) return;
      await _db.setBusinessDayForStore(
        _remoteStoreUuid,
        result['business_day'] as Map<String, dynamic>,
      );
      await _refresh();
    } on DioException catch (error) {
      _message(_serverMessage(error));
    }
  }

  Future<void> _startShift() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final input = await showDialog<ShiftPinAmountInput>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ShiftPinAmountDialog(
        title: 'Start Shift',
        amountTitle: 'Opening float',
        amountLabel: 'Opening cash',
        actionLabel: 'Start shift',
        verifyPin: _verifyPin,
      ),
    );
    if (input == null || !context.mounted) return;
    if (_localMode) {
      final shift = {
        'uuid': const Uuid().v4(),
        'status': 'open',
        'cashier_id': input.member['id'],
        'cashier_name': input.member['name'],
        'cashier_role': input.member['role'],
        'business_day_uuid': _day?['uuid'],
        'opening_cash': input.amount,
        'started_at': DateTime.now().toIso8601String(),
      };
      await _db.setSingleton('current_shift', shift);
      if (!context.mounted) return;
      await _refresh();
      return;
    }
    if (!_online) {
      _message('Starting a shift requires a server connection.');
      return;
    }
    final uuid = const Uuid().v4();
    try {
      final result = await _api.post(
        'shifts/start',
        data: {
          'uuid': uuid,
          'pin': input.pin,
          'cashier_id': input.member['id'],
          'opening_cash': input.amount,
          'device_name': 'android-register',
        },
      );
      if (!context.mounted) return;
      final shift = Map<String, dynamic>.from(result['shift'] as Map);
      await _db.setSingleton('current_shift', shift);
      await _refresh();
    } on DioException catch (error) {
      _message(_serverMessage(error));
    }
  }

  Future<void> _lock() async {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _locked = true);
  }

  Future<void> _handleSystemBack() async {
    if (!mounted) return;
    if (_drawerOpen) {
      _scaffoldKey.currentState?.closeDrawer();
      return;
    }
    if (_locked) return;
    if (_tab != 0) {
      setState(() => _tab = 0);
      return;
    }
    if (_cart.isEmpty) return;

    final choice = await showDialog<_CartExitChoice>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Leave the register?'),
        content: Text(
          'This cart has ${_cart.length} item(s) and has not been saved.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, _CartExitChoice.stay),
            child: const Text('Stay'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, _CartExitChoice.park),
            child: const Text('Park Order'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(dialogContext, _CartExitChoice.discard),
            child: const Text('Discard & Exit'),
          ),
        ],
      ),
    );
    if (!mounted || choice == null || choice == _CartExitChoice.stay) return;

    if (choice == _CartExitChoice.park) {
      if (!await _parkCurrentCart() || !mounted) return;
    } else {
      setState(() {
        _cart.clear();
        _seniorPwd = false;
        _scPwdId = null;
        _scPwdName = null;
        _cartDiscount = null;
        _discountAuthorization = null;
        _loyaltyRedeem = false;
        _pointsCustomer = null;
        _redeemPoints.clear();
        _customer = null;
        _orderType = 'take_out';
        _tableLabel = null;
      });
    }

    await SystemNavigator.pop();
  }

  Future<void> _unlock() async {
    final pin = await _requestPin('Enter PIN to unlock');
    if (pin == null || !context.mounted) return;
    final member = await _verifyPin(pin);
    if (!context.mounted) return;
    if (member == null) {
      _message('PIN not recognized.');
      return;
    }
    setState(() => _locked = false);
  }

  Future<void> _showShiftDrawer() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final action = await showModalBottomSheet<_ShiftDrawerAction>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        top: false,
        minimum: const EdgeInsets.only(bottom: 12),
        child: Wrap(
          children: [
            if (_shift == null)
              const ListTile(
                leading: Icon(Icons.info_outline),
                title: Text('No active shift'),
                subtitle: Text('Start a shift to access shift actions.'),
              )
            else
              ListTile(
                leading: const Icon(Icons.receipt_long),
                title: const Text('X-Reading'),
                subtitle: const Text('View live shift totals'),
                onTap: () =>
                    Navigator.pop(context, _ShiftDrawerAction.xReading),
              ),
            if (_shift != null) ...[
              ListTile(
                leading: const Icon(Icons.add_circle_outline),
                title: const Text('Cash In · Petty Cash'),
                onTap: () =>
                    Navigator.pop(context, _ShiftDrawerAction.pettyCashIn),
              ),
              ListTile(
                leading: const Icon(Icons.remove_circle_outline),
                title: const Text('Cash Out · Petty Cash'),
                onTap: () =>
                    Navigator.pop(context, _ShiftDrawerAction.pettyCashOut),
              ),
              ListTile(
                leading: const Icon(Icons.lock_clock),
                title: const Text('End Shift'),
                onTap: () =>
                    Navigator.pop(context, _ShiftDrawerAction.endShift),
              ),
            ],
            if (_day != null)
              ListTile(
                leading: const Icon(Icons.summarize),
                title: const Text('End of Day Z-Reading'),
                onTap: () => Navigator.pop(context, _ShiftDrawerAction.endDay),
              ),
            if (_day != null && _shift == null)
              ListTile(
                leading: const Icon(Icons.play_arrow),
                title: const Text('Start Shift'),
                onTap: () =>
                    Navigator.pop(context, _ShiftDrawerAction.startShift),
              ),
            if (_day == null)
              ListTile(
                leading: const Icon(Icons.today),
                title: const Text('Start Business Day'),
                onTap: () =>
                    Navigator.pop(context, _ShiftDrawerAction.startDay),
              ),
          ],
        ),
      ),
    );
    if (!context.mounted || action == null) return;
    switch (action) {
      case _ShiftDrawerAction.xReading:
        await _showXReading();
        break;
      case _ShiftDrawerAction.pettyCashIn:
        await _recordPettyCash(PosPettyCashMovementType.cashIn);
        break;
      case _ShiftDrawerAction.pettyCashOut:
        await _recordPettyCash(PosPettyCashMovementType.cashOut);
        break;
      case _ShiftDrawerAction.endShift:
        await _endShift();
        break;
      case _ShiftDrawerAction.endDay:
        await _endDay();
        break;
      case _ShiftDrawerAction.startShift:
        await _startShift();
        break;
      case _ShiftDrawerAction.startDay:
        await _startDay();
        break;
    }
  }

  Future<void> _showXReading() async {
    if (_localMode) {
      final result = await _localSummaryWithDrawer(
        shiftUuid: '${_shift?['uuid']}',
      );
      if (!mounted) return;
      result['opening_cash'] = _number(_shift?['opening_cash']);
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('X-Reading · Current shift'),
          content: SizedBox(
            width: 520,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _xReadingPreview(result),
                ThermalPrintButton(
                  label: 'Print X-Reading',
                  onPrint: () => ref
                      .read(posPrintControllerProvider)
                      .printShiftReport(
                        report: result,
                        isClosed: false,
                        storeName: '${_settings['store_name'] ?? 'CA POS'}',
                        printerSettings: _storeSettings,
                      ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Close'),
            ),
          ],
        ),
      );
      return;
    }
    if (!_online) {
      _message('X-Reading requires a server connection.');
      return;
    }
    try {
      final result = await _api.get('shifts/current/x-reading');
      if (!mounted) return;
      final shiftId = '${_shift?['uuid'] ?? ''}';
      if (shiftId.isNotEmpty) {
        result.addAll(await _db.drawerSummaryCentavos(shiftId));
        if (!mounted) return;
      }
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('X-Reading · Live totals'),
          content: SizedBox(
            width: 520,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _xReadingPreview(result),
                ThermalPrintButton(
                  label: 'Print X-Reading',
                  onPrint: () => ref
                      .read(posPrintControllerProvider)
                      .printShiftReport(
                        report: result,
                        isClosed: false,
                        storeName: '${_settings['store_name'] ?? 'CA POS'}',
                        printerSettings: _storeSettings,
                      ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    } on DioException catch (error) {
      _message(_serverMessage(error));
    }
  }

  Future<void> _recordPettyCash(PosPettyCashMovementType movementType) async {
    if (!_requireOnlineAction()) return;
    final shift = _shift;
    final shiftId = '${shift?['uuid'] ?? ''}';
    if (shift == null || shiftId.isEmpty) {
      _message('Start an open shift before recording petty cash.');
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    final isCashIn = movementType == PosPettyCashMovementType.cashIn;
    final input = await showDialog<ShiftPinAmountInput>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ShiftPinAmountDialog(
        title: isCashIn ? 'Cash In · Petty Cash' : 'Cash Out · Petty Cash',
        amountTitle: isCashIn ? 'Cash-in amount' : 'Cash-out amount',
        amountLabel: 'Amount',
        actionLabel: isCashIn ? 'Record cash in' : 'Record cash out',
        verifyPin: (pin) => _verifyPin(pin, adminOnly: true),
        requireReason: true,
        requirePositiveAmount: true,
        reasonLabel: isCashIn ? 'Top-up reason' : 'Expense reason',
      ),
    );
    if (input == null || !context.mounted) return;
    try {
      final pettyCashId = const Uuid().v4();
      final amountCentavos = (input.amount * 100).round();
      final recorded = await runOnlineOnlyAction<bool>(
        available: canRunOnlineAction(online: _online, localMode: _localMode),
        onMessage: _message,
        action: () async {
          final isCashIn = movementType == PosPettyCashMovementType.cashIn;
          final response = await _api.syncPettyCashMovements([
            {
              'id': pettyCashId,
              'shift_id': shiftId,
              'movement_type': isCashIn ? 'PETTY_CASH_IN' : 'PETTY_CASH_OUT',
              'amount_centavos': isCashIn ? amountCentavos : -amountCentavos,
              'authorized_by_user_id': input.member['id'],
              'authorized_by_role': input.member['role'],
              'reason': input.reason,
            },
          ]);
          final failure = _batchSyncFailure(
            response,
            requested: 1,
            action: 'petty cash movement',
          );
          if (failure != null) throw StateError(failure);
          return _db.recordPettyCashMovement(
            pettyCashId: pettyCashId,
            shiftId: shiftId,
            amountCentavos: amountCentavos,
            movementType: movementType,
            reason: input.reason,
            authorizedBy: input.member,
          );
        },
      );
      if (!context.mounted) return;
      if (recorded == null) return;
      _message(
        recorded ? '${isCashIn ? 'Cash In' : 'Cash Out'} recorded.' : 'This petty cash movement was already recorded; no duplicate was added.',
      );
      await _refresh();
    } on PosPettyCashException catch (error) {
      if (!context.mounted) return;
      _message(error.message);
    } on DioException catch (error) {
      if (!context.mounted) return;
      _message(_serverMessage(error));
    } on StateError catch (error) {
      if (!context.mounted) return;
      _message(error.message);
    }
  }

  Future<Map<String, dynamic>> _localSummaryWithDrawer({
    String? shiftUuid,
  }) async {
    final summary = _localSummary(shiftUuid: shiftUuid);
    if (shiftUuid == null || shiftUuid.isEmpty) return summary;
    final drawer = await _db.drawerSummaryCentavos(shiftUuid);
    summary.addAll(drawer);
    final expectedCash = (drawer['expectedCashCentavos'] ?? 0) / 100;
    summary['expected_cash_total'] = expectedCash;
    summary['actual_cash_total'] = expectedCash;
    return summary;
  }

  Future<void> _endShift() async {
    final shift = _shift;
    if (shift == null) {
      _message('There is no active shift.');
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    final input = await showDialog<ShiftPinAmountInput>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ShiftPinAmountDialog(
        title: 'End Shift',
        amountTitle: 'Actual cash count',
        amountLabel: 'Cash counted',
        actionLabel: 'End shift',
        verifyPin: _verifyPin,
      ),
    );
    if (input == null || !context.mounted) return;
    if (_localMode) {
      await _db.closeShift(
        shiftId: '${shift['uuid']}',
        countedCashCents: (input.amount * 100).round(),
        closedByUserId: input.member['id'] ?? '',
        closedByRole: '${input.member['role'] ?? ''}',
      );
      if (!context.mounted) return;
      setState(() => _locked = true);
      await _refresh();
      return;
    }
    if (!_online) {
      _message('Ending a shift requires a server connection.');
      return;
    }
    try {
      await _api.post(
        'shifts/end',
        data: {
          'shift_uuid': shift['uuid'],
          'pin': input.pin,
          'actual_cash': input.amount,
        },
      );
      if (!context.mounted) return;
      await _db.closeShift(
        shiftId: '${shift['uuid']}',
        countedCashCents: (input.amount * 100).round(),
        closedByUserId: input.member['id'] ?? '',
        closedByRole: '${input.member['role'] ?? ''}',
      );
      if (!context.mounted) return;
      setState(() => _locked = true);
      await _refresh();
    } on DioException catch (error) {
      _message(_serverMessage(error));
    }
  }

  Future<void> _endLocalDay() async {
    if (_shift != null) {
      _message('Close the active shift before ending the business day.');
      return;
    }
    final pin = await _requestPin('Admin PIN to close business day');
    if (!context.mounted || pin == null) return;
    final member = await _verifyPin(pin, adminOnly: true);
    if (!mounted) return;
    if (member == null) {
      _message('PIN not recognized as an administrator or manager PIN.');
      return;
    }
    final reading = _localSummary();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Close local business day?'),
        content: _zReadingPreview(reading),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Close day'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    FocusManager.instance.primaryFocus?.unfocus();
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => _ZReadingScreen(
          reading: reading,
          settings: _settings,
          printerSettings: _storeSettings,
          printController: ref.read(posPrintControllerProvider),
        ),
      ),
    );
    if (!mounted) return;
    await _db.closeLocalBusinessDay(
      reading: reading,
      cumulativeGrandTotal: _number(reading['cumulative_grand_total']),
    );
    if (!mounted) return;
    setState(() => _locked = true);
    await _refresh();
  }

  Map<String, dynamic> _localSummary({String? shiftUuid}) {
    final businessDate =
        '${_day?['business_date'] ?? DateTime.now().toIso8601String().substring(0, 10)}';
    final shift = shiftUuid != null && _shift?['uuid'] == shiftUuid
        ? _shift
        : null;
    var gross = 0.0;
    var discounts = 0.0;
    var net = 0.0;
    var cash = 0.0;
    var gcash = 0.0;
    var maya = 0.0;
    var transactions = 0;
    var loyaltyDiscounts = 0.0;
    var voidedCount = 0;
    var voidedSalesTotal = 0.0;
    var dayNetSales = 0.0;
    var taxableSales = 0.0;
    var vatAmount = 0.0;
    var vatExemptSales = 0.0;
    var zeroRatedSales = 0.0;
    var seniorPwdDiscount = 0.0;
    final dayReceipts = <Map<String, dynamic>>[];
    for (final receipt in _receipts) {
      final sale = receipt['sale'] is Map
          ? Map<String, dynamic>.from(receipt['sale'] as Map)
          : receipt;
      final receiptDayId =
          '${receipt['business_day_id'] ?? sale['business_day_id'] ?? ''}';
      final soldAt = DateTime.tryParse('${sale['sold_at'] ?? ''}');
      final matchesDay =
          receiptDayId == _businessDayId ||
          (receiptDayId.isEmpty &&
              soldAt?.toLocal().toIso8601String().substring(0, 10) ==
                  businessDate);
      if (!matchesDay) continue;
      dayReceipts.add(receipt);
      if (sale['status'] == 'completed') {
        dayNetSales += _number(sale['grand_total']);
      }
      if (shiftUuid != null && sale['shift_uuid'] != shiftUuid) continue;
      if (sale['status'] != 'completed' && sale['status'] != 'voided') continue;
      gross += _number(sale['subtotal']);
      if (sale['status'] == 'voided') {
        voidedCount++;
        voidedSalesTotal += _number(sale['grand_total']);
        continue;
      }
      discounts += _number(sale['discount_amount']);
      loyaltyDiscounts += _number(sale['loyalty_discount_php']);
      net += _number(sale['grand_total']);
      transactions++;
      taxableSales += _number(
        receipt['taxable_sales_total'] ??
            (receipt['tax_snapshot'] is Map
                ? (receipt['tax_snapshot'] as Map)['taxable_sales_total']
                : null),
      );
      vatAmount += _number(
        receipt['vat_amount'] ??
            (receipt['tax_snapshot'] is Map
                ? (receipt['tax_snapshot'] as Map)['vat_amount']
                : null),
      );
      vatExemptSales += _number(
        receipt['vat_exempt_sales_total'] ??
            (receipt['tax_snapshot'] is Map
                ? (receipt['tax_snapshot'] as Map)['vat_exempt_sales_total']
                : null),
      );
      zeroRatedSales += _number(
        receipt['zero_rated_sales_total'] ??
            (receipt['tax_snapshot'] is Map
                ? (receipt['tax_snapshot'] as Map)['zero_rated_sales_total']
                : null),
      );
      seniorPwdDiscount += _number(
        receipt['senior_pwd_discount_amount'] ??
            (receipt['tax_snapshot'] is Map
                ? (receipt['tax_snapshot'] as Map)['senior_pwd_discount_amount']
                : null),
      );
      final payments = sale['payments'];
      if (payments is List) {
        for (final payment in payments.whereType<Map>()) {
          final amount = _number(payment['amount']);
          switch (payment['method']) {
            case 'cash':
              cash += amount;
              break;
            case 'gcash':
              gcash += amount;
              break;
            case 'maya':
              maya += amount;
              break;
          }
        }
      }
    }
    final dayCartVoids = _cartVoidLogs.where((log) {
      if ('${log['business_day_id'] ?? ''}' != _businessDayId) return false;
      return shiftUuid == null || log['shift_uuid'] == shiftUuid;
    }).toList();
    dayReceipts.sort((a, b) {
      final aOrder = a['daily_order_no'];
      final bOrder = b['daily_order_no'];
      return _number(aOrder).compareTo(_number(bOrder));
    });
    final firstReceiptNo = dayReceipts.isEmpty
        ? null
        : dayReceipts.first['receipt_no'];
    final lastReceiptNo = dayReceipts.isEmpty
        ? null
        : dayReceipts.last['receipt_no'];
    final closedShifts = _day?['closed_shifts'];
    final closedShiftRows = closedShifts is List
        ? closedShifts.whereType<Map>()
        : const <Map>[];
    final actualCash = closedShiftRows.fold<double>(
      0,
      (sum, closed) => sum + _number(closed['actual_cash']),
    );
    final expectedCash = closedShiftRows.fold<double>(
      0,
      (sum, closed) => sum + _number(closed['expected_cash']),
    );
    final shiftExpectedCash = shift == null
        ? 0.0
        : _number(shift['opening_cash']) + cash;
    return {
      'business_date': businessDate,
      'z_reading_number': 'LOCAL-${DateTime.now().millisecondsSinceEpoch}',
      'gross_sales': gross,
      'discounts_total': discounts,
      'net_sales': net,
      'loyalty_discounts_total': loyaltyDiscounts,
      'cash_total': cash,
      'gcash_total': gcash,
      'maya_total': maya,
      'actual_cash_total': shift == null ? actualCash : shiftExpectedCash,
      'expected_cash_total': shift == null ? expectedCash : shiftExpectedCash,
      'cash_variance_total': shift == null ? actualCash - expectedCash : 0.0,
      'transactions_count': transactions,
      'voided_count': voidedCount,
      'voided_sales_total': voidedSalesTotal,
      'cart_void_count': dayCartVoids.length,
      'cart_void_total': dayCartVoids.fold<double>(
        0,
        (total, log) => total + _number(log['line_value']),
      ),
      'taxable_sales_total': taxableSales,
      'vat_amount_total': vatAmount,
      'vat_exempt_sales_total': vatExemptSales,
      'zero_rated_sales_total': zeroRatedSales,
      'senior_pwd_discount_amount': seniorPwdDiscount,
      'tax_regime': switch (_taxRegime) {
        accounting.TaxRegime.vatRegistered => 'VAT_REGISTERED',
        accounting.TaxRegime.nonVat => 'NON_VAT',
        accounting.TaxRegime.percentageTax => 'PERCENTAGE_TAX',
      },
      'accountant_review_required':
          _taxRegime == accounting.TaxRegime.percentageTax,
      'first_receipt_no': firstReceiptNo,
      'last_receipt_no': lastReceiptNo,
      'cumulative_grand_total': _cumulativeGrandTotal + dayNetSales,
    };
  }

  Future<void> _endDay() async {
    if (_day == null) {
      _message('There is no active business day.');
      return;
    }
    if (_localMode) {
      await _endLocalDay();
      return;
    }
    if (!_online) {
      _message('Z-Reading requires a server connection.');
      return;
    }
    try {
      final preview = await _api.get('business-day/z-reading-preview');
      if (!context.mounted) return;
      if (preview['can_close'] != true) {
        _message('Close all cashier shifts before ending the business day.');
        return;
      }
      if (!mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Z-Reading summary'),
          content: _zReadingPreview(preview),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Continue'),
            ),
          ],
        ),
      );
      if (!context.mounted) return;
      if (confirmed != true) return;
      final pin = await _requestPin('Admin PIN to close business day');
      if (pin == null || !context.mounted) return;
      final member = await _verifyPin(pin, adminOnly: true);
      if (!context.mounted) return;
      if (member == null) {
        _message('PIN not recognized as an administrator or manager PIN.');
        return;
      }
      final result = await _api.post(
        'business-day/end',
        data: {'pin': pin, 'notes': null},
      );
      final closed = Map<String, dynamic>.from(result['business_day'] as Map);
      if (!mounted || !context.mounted) return;
      FocusManager.instance.primaryFocus?.unfocus();
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => _ZReadingScreen(
            reading: closed,
            settings: _settings,
            printerSettings: _storeSettings,
            printController: ref.read(posPrintControllerProvider),
          ),
        ),
      );
      if (!context.mounted) return;
      await _db.setBusinessDayForStore(_remoteStoreUuid, null);
      await _db.setSingleton('current_shift', null);
      if (!context.mounted) return;
      setState(() => _locked = true);
      await _refresh();
    } on DioException catch (error) {
      _message(_serverMessage(error));
    }
  }

  List<Map<String, dynamic>> _activeVariants(Map<String, dynamic> product) {
    final variants = product['variants'];
    if (variants is! List) return [];
    return variants
        .whereType<Map>()
        .map((variant) => Map<String, dynamic>.from(variant))
        .where((variant) => variant['is_active'] != false)
        .toList();
  }

  Future<Map<String, dynamic>?> _chooseVariant(
    Map<String, dynamic> product,
    List<Map<String, dynamic>> variants,
  ) => showModalBottomSheet<Map<String, dynamic>>(
    context: context,
    showDragHandle: true,
    builder: (context) => SafeArea(
      top: false,
      minimum: const EdgeInsets.only(bottom: 12),
      child: ListView(
        shrinkWrap: true,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              'Choose ${product['name']} option',
              style: Theme.of(context).textTheme.titleLarge,
            ),
          ),
          for (final variant in variants)
            ListTile(
              title: Text('${variant['name'] ?? 'Option'}'),
              subtitle: variant['sku'] == null
                  ? null
                  : Text('SKU ${variant['sku']}'),
              trailing: Text(
                '₱${_money(variant['selling_price'])}',
                style: AppTextStyles.price,
              ),
              onTap: () => Navigator.pop(context, variant),
            ),
        ],
      ),
    ),
  );

  String _cartKey(
    Map<String, dynamic> product,
    Map<String, dynamic>? variant,
  ) => product['is_open_price'] == true
      ? 'open:${product['open_price_id']}'
      : '${product['id']}:${variant?['id'] ?? 'base'}';

  double _cartQuantityForProduct(int productId) => _cart.values
      .where((line) => line.product['id'] == productId)
      .fold<double>(0, (total, line) => total + line.quantity);

  bool _canAddQuantity(Map<String, dynamic> product, double quantity) {
    if (_allowNegativeStock || product['track_inventory'] != true) return true;
    final productId = product['id'];
    if (productId is! int) {
      _message('${product['name']}: catalog item is unavailable.');
      return false;
    }
    final stock = _number(product['stock_qty']);
    final inCart = _cartQuantityForProduct(productId);
    final remaining = stock - inCart;
    if (quantity <= remaining + 0.000001) return true;
    final label = remaining <= 0
        ? 'No stock remaining'
        : 'Only ${remaining.toStringAsFixed(2)} ${product['unit_name'] ?? 'units'} remaining';
    _message('${product['name']}: $label.');
    return false;
  }

  Future<void> _addProduct(
    Map<String, dynamic> product, {
    Map<String, dynamic>? selectedVariant,
  }) async {
    var variant = selectedVariant;
    final variants = _activeVariants(product);
    if (variant == null &&
        (product['has_variants'] == true || variants.isNotEmpty)) {
      if (variants.isEmpty) {
        _message('No active options are available for this product.');
        return;
      }
      variant = await _chooseVariant(product, variants);
      if (!mounted || variant == null) return;
    }
    final allowsDecimal = product['allows_decimal_quantity'] == true || _isBulk;
    var quantity = 1.0;
    if (allowsDecimal) {
      final controller = TextEditingController(text: '0.25');
      final entered = await showDialog<double>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Weight · ${product['unit_name'] ?? 'kg'}'),
          content: TextField(
            controller: controller,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: 'Quantity (${product['unit_name'] ?? 'kg'})',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.pop(context, double.tryParse(controller.text)),
              child: const Text('Add'),
            ),
          ],
        ),
      );
      controller.dispose();
      if (!mounted) return;
      if (entered == null || entered <= 0) return;
      quantity = entered;
    }
    if (!mounted) return;
    if (!_canAddQuantity(product, quantity)) return;
    final key = _cartKey(product, variant);
    final line = _cart.putIfAbsent(key, () => _CartLine(product, variant));
    setState(() => line.quantity += quantity);
  }

  Future<void> _addOpenPriceItem() async {
    final item = await showDialog<_OpenPriceInput>(
      context: context,
      builder: (_) => const _OpenPriceDialog(),
    );
    if (!mounted || item == null) return;
    final id = const Uuid().v4();
    final product = <String, dynamic>{
      'open_price_id': id,
      'is_open_price': true,
      'name': item.name,
      'selling_price': item.unitPriceCentavos / 100,
      'tax_category': 'standard',
      'sc_pwd_eligible': item.scPwdEligible,
      'track_inventory': false,
      'stock_qty': 0,
      'allows_decimal_quantity': false,
    };
    final line = _CartLine(product, null, uuid: id, isOpenPrice: true)
      ..quantity = item.quantity;
    setState(() => _cart[id] = line);
  }

  Map<String, dynamic> _parkedProductSnapshot(Map<String, dynamic> product) => {
    'id': product['id'],
    'name': product['name'],
    'sku': product['sku'],
    'barcode': product['barcode'],
    'category_id': product['category_id'],
    'tax_category': product['tax_category'],
    'track_inventory': product['track_inventory'] == true,
    'stock_qty': product['stock_qty'],
    'low_stock_threshold': product['low_stock_threshold'],
    'unit_name': product['unit_name'],
    'allows_decimal_quantity': product['allows_decimal_quantity'] == true,
    'sc_pwd_eligible': product['sc_pwd_eligible'] == true,
    'selling_price_centavos': accounting.centsFromPesos(
      _number(product['selling_price']),
    ),
    'cost_price_centavos': accounting.centsFromPesos(
      _number(product['cost_price']),
    ),
    'wholesale_price_centavos': product['wholesale_price'] == null
        ? null
        : accounting.centsFromPesos(_number(product['wholesale_price'])),
  };

  Map<String, dynamic> _parkedVariantSnapshot(Map<String, dynamic>? variant) {
    if (variant == null) return <String, dynamic>{};
    return {
      'id': variant['id'],
      'name': variant['name'],
      'sku': variant['sku'],
      'barcode': variant['barcode'],
      'stock_qty': variant['stock_qty'],
      'selling_price_centavos': accounting.centsFromPesos(
        _number(variant['selling_price']),
      ),
      'cost_price_centavos': accounting.centsFromPesos(
        _number(variant['cost_price']),
      ),
    };
  }

  Map<String, dynamic> _discountToParkedPayload(_DiscountSpec? discount) {
    if (discount == null) return <String, dynamic>{};
    return {
      'kind': discount.kind.name,
      if (discount.kind == _DiscountKind.fixed)
        'value_centavos': accounting.centsFromPesos(discount.value)
      else
        'percentage_basis_points': (discount.value * 100).round(),
      'reason': discount.reason,
    };
  }

  _DiscountSpec? _discountFromParkedPayload(dynamic value) {
    if (value is! Map) return null;
    final kind = '${value['kind']}';
    if (kind == _DiscountKind.fixed.name && value['value_centavos'] is num) {
      return _DiscountSpec(
        kind: _DiscountKind.fixed,
        value: (value['value_centavos'] as num).toDouble() / 100,
        reason: '${value['reason'] ?? ''}',
      );
    }
    if (kind == _DiscountKind.percentage.name &&
        value['percentage_basis_points'] is num) {
      return _DiscountSpec(
        kind: _DiscountKind.percentage,
        value: (value['percentage_basis_points'] as num).toDouble() / 100,
        reason: '${value['reason'] ?? ''}',
      );
    }
    return null;
  }

  Map<String, dynamic> _cartPayloadForParking() {
    final amounts = _cartAmounts();
    return {
      'version': 1,
      'lines': [
        for (final line in _cart.values)
          {
            'uuid': line.uuid,
            'is_open_price': line.isOpenPrice,
            'product': _parkedProductSnapshot(line.product),
            'variant': _parkedVariantSnapshot(line.variant),
            'unit_price_centavos': accounting.centsFromPesos(_linePrice(line)),
            'quantity': line.quantity,
            'sc_pwd_eligible': line.scPwdEligible,
            'line_discount': _discountToParkedPayload(line.discount),
            'modifiers': [
              for (final modifier in line.modifiers)
                {
                  'id': modifier['id'],
                  'name': modifier['name'],
                  'additional_price_centavos': accounting.centsFromPesos(
                    _number(modifier['additional_price']),
                  ),
                },
            ],
            'assigned_staff_id': line.assignedStaffId,
            'batch_number': line.batchNumber,
            'expiry_date': line.expiryDate,
            'item_note': line.itemNote,
          },
      ],
      'cart_state': {
        'senior_pwd': _seniorPwd,
        'sc_pwd_id': _scPwdId,
        'sc_pwd_name': _scPwdName,
        'cart_discount': _discountToParkedPayload(_cartDiscount),
        'discount_authorization': _discountAuthorization == null
            ? null
            : {
                'authorized_by_user_id':
                    _discountAuthorization!['authorized_by_user_id'],
                'authorized_by_role':
                    _discountAuthorization!['authorized_by_role'],
                'authorized_at': _discountAuthorization!['authorized_at'],
                'discount_reason': _discountAuthorization!['discount_reason'],
              },
        'loyalty_redeem': _loyaltyRedeem,
        'points_customer_id': _pointsCustomer?['id'],
        'redeem_points': _redeemPoints.text.trim(),
        'order_type': _orderType,
        'table_label': _tableLabel,
        'total_centavos': accounting.centsFromPesos(amounts.total),
      },
    };
  }

  Future<bool> _parkCurrentCart() async {
    if (_cart.isEmpty) return false;
    final details = await showDialog<_ParkOrderDetails>(
      context: context,
      builder: (_) =>
          _ParkOrderDialog(defaultLabel: 'Order #${_parkedOrders.length + 1}'),
    );
    if (!mounted || details == null) return false;
    final amounts = _cartAmounts();
    try {
      await _db.parkOrder(
        id: const Uuid().v4(),
        label: details.label,
        note: details.note,
        cartPayload: _cartPayloadForParking(),
        itemCount: _cart.length,
        subtotalCentavos: accounting.centsFromPesos(amounts.subtotal),
        createdByUserId: _shift?['cashier_id']?.toString(),
        createdByRole: _shift?['cashier_role']?.toString(),
      );
      if (!mounted) return false;
      setState(() {
        _cart.clear();
        _seniorPwd = false;
        _scPwdId = null;
        _scPwdName = null;
        _cartDiscount = null;
        _discountAuthorization = null;
        _loyaltyRedeem = false;
        _pointsCustomer = null;
        _redeemPoints.clear();
      });
      await _refreshParkedOrders();
      if (!mounted) return false;
      _message('Order parked.');
      return true;
    } catch (error) {
      if (!mounted) return false;
      _message('Order could not be parked: $error');
      return false;
    }
  }

  Future<void> _refreshParkedOrders() async {
    final orders = await _db.parkedOrders();
    if (!mounted) return;
    setState(() => _parkedOrders = orders);
  }

  int _parkedTotalCentavos(Map<String, dynamic> order) {
    final payload = jsonDecode(order['cart_payload_json']! as String);
    if (payload is Map && payload['cart_state'] is Map) {
      final total = (payload['cart_state'] as Map)['total_centavos'];
      if (total is num) return total.toInt();
    }
    return (order['subtotal_centavos'] as num).toInt();
  }

  Future<void> _showParkedOrders() async {
    final orders = await _db.parkedOrders();
    if (!mounted) return;
    setState(() => _parkedOrders = orders);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) => SafeArea(
          child: SizedBox(
            height: MediaQuery.sizeOf(sheetContext).height * .72,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    'Parked Orders (${orders.length})',
                    style: Theme.of(sheetContext).textTheme.titleLarge,
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: orders.isEmpty
                      ? const Center(child: Text('No parked orders.'))
                      : ListView.builder(
                          itemCount: orders.length,
                          itemBuilder: (context, index) {
                            final order = orders[index];
                            final created = DateTime.tryParse(
                              '${order['created_at']}',
                            );
                            return ListTile(
                              title: Text('${order['label']}'),
                              subtitle: Text(
                                '${order['item_count']} items · ${_money(_parkedTotalCentavos(order) / 100)}'
                                '${'${order['note'] ?? ''}'.trim().isEmpty ? '' : '\n${order['note']}'}'
                                '${created == null ? '' : '\n${created.toLocal()}'}',
                              ),
                              isThreeLine: true,
                              trailing: Wrap(
                                spacing: 4,
                                children: [
                                  IconButton(
                                    tooltip: 'Resume order',
                                    onPressed: () async {
                                      Navigator.pop(sheetContext);
                                      await _resumeParkedOrder(
                                        '${order['id']}',
                                      );
                                    },
                                    icon: const Icon(Icons.play_arrow),
                                  ),
                                  IconButton(
                                    tooltip: 'Discard order',
                                    onPressed: () async {
                                      final discarded =
                                          await _discardParkedOrder(
                                            '${order['id']}',
                                          );
                                      if (!discarded || !sheetContext.mounted) {
                                        return;
                                      }
                                      orders.removeWhere(
                                        (candidate) =>
                                            candidate['id'] == order['id'],
                                      );
                                      setSheetState(() {});
                                    },
                                    icon: const Icon(Icons.delete_outline),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<bool> _discardParkedOrder(String id) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Discard parked order?'),
        content: const Text('This removes the saved cart from this device.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Keep order'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return false;
    final discarded = await _db.discardParkedOrder(id);
    if (!mounted) return false;
    if (discarded) {
      setState(() {
        _parkedOrders.removeWhere((order) => order['id'] == id);
      });
    }
    return discarded;
  }

  Future<void> _resumeParkedOrder(String id) async {
    final parkedOrder = await _db.parkedOrderById(id);
    if (!mounted) return;
    if (parkedOrder == null) {
      _message('Parked order is no longer available.');
      await _refreshParkedOrders();
      return;
    }
    if (_cart.isNotEmpty) {
      final choice = await showDialog<_ResumeParkedChoice>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Replace current cart?'),
          content: const Text(
            'Park the current cart first, replace it, or cancel.',
          ),
          actions: [
            TextButton(
              onPressed: () =>
                  Navigator.pop(dialogContext, _ResumeParkedChoice.cancel),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () =>
                  Navigator.pop(dialogContext, _ResumeParkedChoice.parkCurrent),
              child: const Text('Park current'),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.pop(dialogContext, _ResumeParkedChoice.replace),
              child: const Text('Replace'),
            ),
          ],
        ),
      );
      if (!mounted || choice == null || choice == _ResumeParkedChoice.cancel) {
        return;
      }
      if (choice == _ResumeParkedChoice.parkCurrent &&
          !await _parkCurrentCart()) {
        return;
      }
      if (!mounted) return;
    }
    final decoded = jsonDecode(parkedOrder['cart_payload_json']! as String);
    if (decoded is! Map) {
      _message(
        'This parked order has invalid cart data and cannot be resumed.',
      );
      return;
    }
    final payload = Map<String, dynamic>.from(decoded);
    final rawLines = payload['lines'];
    if (rawLines is! List || rawLines.isEmpty) {
      _message('This parked order has no cart lines.');
      return;
    }
    final restored = <String, _CartLine>{};
    final warnings = <String>[];
    for (final rawLine in rawLines.whereType<Map>()) {
      final saved = Map<String, dynamic>.from(rawLine);
      final openPrice = saved['is_open_price'] == true;
      final savedProduct = saved['product'] is Map
          ? Map<String, dynamic>.from(saved['product'] as Map)
          : <String, dynamic>{};
      final productId = savedProduct['id'];
      Map<String, dynamic> product = savedProduct;
      Map<String, dynamic>? liveProduct;
      if (!openPrice && productId != null) {
        for (final candidate in _products) {
          if ('${candidate['id']}' == '$productId') {
            liveProduct = candidate;
            break;
          }
        }
        if (liveProduct == null) {
          warnings.add(
            '${savedProduct['name'] ?? 'A catalog item'} is no longer in the catalog.',
          );
        } else {
          final available = _number(liveProduct['stock_qty']);
          final needed = _number(saved['quantity']);
          if (liveProduct['track_inventory'] == true && needed > available) {
            warnings.add(
              '${liveProduct['name']}: ${available.toStringAsFixed(2)} in stock, ${needed.toStringAsFixed(2)} requested.',
            );
          }
          product = {
            ...savedProduct,
            ...liveProduct,
            'name': savedProduct['name'] ?? liveProduct['name'],
            'selling_price':
                _number(savedProduct['selling_price_centavos']) / 100,
            'cost_price': _number(savedProduct['cost_price_centavos']) / 100,
            'wholesale_price': savedProduct['wholesale_price_centavos'] == null
                ? null
                : _number(savedProduct['wholesale_price_centavos']) / 100,
          };
        }
      } else {
        product = {
          ...savedProduct,
          'id': null,
          'is_open_price': true,
          'open_price_id': saved['uuid'],
          'name': savedProduct['name'] ?? 'Open Item',
          'selling_price': _number(saved['unit_price_centavos']) / 100,
          'tax_category': 'standard',
          'track_inventory': false,
          'stock_qty': 0,
          'allows_decimal_quantity': false,
        };
      }
      final rawVariant = saved['variant'];
      final variant = rawVariant is Map && rawVariant.isNotEmpty
          ? <String, dynamic>{
              ...Map<String, dynamic>.from(rawVariant),
              'selling_price':
                  _number(rawVariant['selling_price_centavos']) / 100,
              'cost_price': _number(rawVariant['cost_price_centavos']) / 100,
            }
          : null;
      final line =
          _CartLine(
              product,
              variant,
              uuid: '${saved['uuid'] ?? const Uuid().v4()}',
              isOpenPrice: openPrice,
            )
            ..quantity = _number(saved['quantity'])
            ..scPwdEligible = saved['sc_pwd_eligible'] == true
            ..discount = _discountFromParkedPayload(saved['line_discount'])
            ..assignedStaffId = saved['assigned_staff_id'] as int?
            ..batchNumber = saved['batch_number'] as String?
            ..expiryDate = saved['expiry_date'] as String?
            ..itemNote = saved['item_note'] as String?;
      final modifiers = saved['modifiers'];
      if (modifiers is List) {
        line.modifiers.addAll(
          modifiers.whereType<Map>().map(
            (modifier) => {
              'id': modifier['id'],
              'name': modifier['name'],
              'additional_price':
                  _number(modifier['additional_price_centavos']) / 100,
            },
          ),
        );
      }
      restored[_cartKey(product, variant)] = line;
    }
    if (restored.isEmpty) {
      _message('This parked order has no valid cart lines.');
      return;
    }
    if (warnings.isNotEmpty) {
      final resumeAnyway = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Check parked order items'),
          content: Text(
            '${warnings.join('\n')}\n\nResume anyway? Catalog stock checks still apply at checkout.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Resume'),
            ),
          ],
        ),
      );
      if (!mounted || resumeAnyway != true) return;
    }
    final consumed = await _db.resumeParkedOrder(id);
    if (!mounted) return;
    if (consumed == null) {
      _message('Parked order was already resumed or discarded.');
      await _refreshParkedOrders();
      return;
    }
    final state = payload['cart_state'] is Map
        ? Map<String, dynamic>.from(payload['cart_state'] as Map)
        : <String, dynamic>{};
    final pointsCustomerId = state['points_customer_id']?.toString();
    final pointsCustomerRows = pointsCustomerId == null
        ? const <Map<String, dynamic>>[]
        : await _db.db.query(
            'customers',
            where: 'id = ?',
            whereArgs: [pointsCustomerId],
            limit: 1,
          );
    if (!mounted) return;
    setState(() {
      _cart
        ..clear()
        ..addAll(restored);
      _seniorPwd = state['senior_pwd'] == true;
      _scPwdId = state['sc_pwd_id'] as String?;
      _scPwdName = state['sc_pwd_name'] as String?;
      _cartDiscount = _discountFromParkedPayload(state['cart_discount']);
      _discountAuthorization = state['discount_authorization'] is Map
          ? Map<String, dynamic>.from(state['discount_authorization'] as Map)
          : null;
      _loyaltyRedeem = state['loyalty_redeem'] == true;
      _pointsCustomer = pointsCustomerRows.isEmpty
          ? null
          : Map<String, dynamic>.from(pointsCustomerRows.first);
      _redeemPoints.text = '${state['redeem_points'] ?? ''}';
      _orderType = '${state['order_type'] ?? 'take_out'}';
      _tableLabel = state['table_label'] as String?;
    });
    await _refreshParkedOrders();
    if (!mounted) return;
    _message('Order resumed.');
  }

  Future<Map<String, dynamic>?> _authorizeCartVoid() async {
    if (!_requirePinForLineVoid) {
      final cashierId = _shift?['cashier_id'];
      return {
        if (cashierId is int) 'id': cashierId,
        if (_shift?['cashier_name'] != null) 'name': _shift!['cashier_name'],
      };
    }
    final pin = await _requestPin('Owner / Manager PIN to void cart item');
    if (!context.mounted || pin == null) return null;
    final manager = await _verifyPin(pin, adminOnly: true);
    if (!context.mounted) return null;
    if (manager == null) {
      _message('Owner / Manager PIN not recognized.');
    }
    return manager;
  }

  Map<String, dynamic> _cartVoidLog(
    _CartLine line,
    double quantity,
    String reason,
    Map<String, dynamic>? authorizedBy,
  ) {
    final price = _linePrice(line);
    return {
      'uuid': const Uuid().v4(),
      'business_day_id': _day == null ? null : _businessDayId,
      'shift_uuid': _shift?['uuid']?.toString(),
      'product_id': line.product['id'],
      'product_name': line.product['name'] ?? '',
      'variant_name': line.variant?['name'],
      'qty_removed': quantity,
      'unit_price': price,
      'line_value': (price * quantity * 100).round() / 100,
      'authorized_by_user_id': authorizedBy?['id'],
      'authorized_by_name': authorizedBy?['name'],
      'reason': reason,
      'created_at': DateTime.now().toUtc().toIso8601String(),
    };
  }

  Future<void> _decreaseCartLine(String key, VoidCallback? onChanged) async {
    final line = _cart[key];
    if (line == null) return;
    final step = line.product['allows_decimal_quantity'] == true || _isBulk
        ? .25
        : 1.0;
    final removed = line.quantity > step ? step : line.quantity;
    final authorizedBy = line.isOpenPrice ? null : await _authorizeCartVoid();
    if (!context.mounted ||
        (!line.isOpenPrice && _requirePinForLineVoid && authorizedBy == null)) {
      return;
    }
    try {
      if (!line.isOpenPrice) {
        await _db.insertCartVoidLogs([
          _cartVoidLog(
            line,
            removed,
            removed >= line.quantity ? 'item removed' : 'quantity decreased',
            authorizedBy,
          ),
        ]);
      }
      final logs = line.isOpenPrice ? _cartVoidLogs : await _db.cartVoidLogs();
      if (!context.mounted) return;
      setState(() {
        _cartVoidLogs = logs;
        line.quantity -= removed;
        if (line.quantity <= 0) _cart.remove(key);
      });
      onChanged?.call();
    } catch (error) {
      if (!context.mounted) return;
      _message('Cart change could not be recorded: $error');
    }
  }

  Future<void> _increaseCartLine(String key, VoidCallback? onChanged) async {
    final line = _cart[key];
    if (line == null) return;
    final step = line.product['allows_decimal_quantity'] == true || _isBulk
        ? .25
        : 1.0;
    if (!_canAddQuantity(line.product, step)) return;
    setState(() => line.quantity += step);
    onChanged?.call();
  }

  Future<void> _clearCart({VoidCallback? onChanged}) async {
    if (_cart.isEmpty) return;
    final catalogLines = _cart.values
        .where((line) => !line.isOpenPrice)
        .toList();
    final authorizedBy = catalogLines.isEmpty
        ? null
        : await _authorizeCartVoid();
    if (!context.mounted ||
        (catalogLines.isNotEmpty &&
            _requirePinForLineVoid &&
            authorizedBy == null)) {
      return;
    }
    final logs = catalogLines
        .map(
          (line) =>
              _cartVoidLog(line, line.quantity, 'cart cleared', authorizedBy),
        )
        .toList();
    try {
      await _db.insertCartVoidLogs(logs);
      final savedLogs = await _db.cartVoidLogs();
      if (!context.mounted) return;
      setState(() {
        _cartVoidLogs = savedLogs;
        _cart.clear();
        _seniorPwd = false;
        _loyaltyRedeem = false;
        _scPwdId = null;
        _scPwdName = null;
        _cartDiscount = null;
        _discountAuthorization = null;
        _customer = null;
        _pointsCustomer = null;
        _redeemPoints.clear();
      });
      onChanged?.call();
    } catch (error) {
      if (!context.mounted) return;
      _message('Cart could not be cleared: $error');
    }
  }

  Future<void> _openScanner() async {
    if (!_canUseCameraScanner) {
      _message(
        'Use the product search field with a connected USB or Bluetooth barcode scanner.',
      );
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    final barcode = await showDialog<String>(
      context: context,
      builder: (context) => Dialog(
        child: SizedBox(
          height: 420,
          child: Column(
            children: [
              AppBar(
                title: const Text('Scan barcode'),
                automaticallyImplyLeading: false,
                actions: [
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              Expanded(
                child: MobileScanner(
                  onDetect: (capture) {
                    final value = capture.barcodes.firstOrNull?.rawValue;
                    if (value != null && context.mounted) {
                      Navigator.pop(context, value);
                    }
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (!context.mounted) return;
    if (barcode == null) return;
    await _addBarcode(barcode.trim());
  }

  Future<void> _addBarcode(String barcode) async {
    if (!context.mounted || barcode.isEmpty) return;
    _search.clear();
    setState(() {});
    for (final product in _products) {
      if (product['barcode'] == barcode || product['sku'] == barcode) {
        await _addProduct(product);
        return;
      }
      for (final variant in _activeVariants(product)) {
        if (variant['barcode'] == barcode || variant['sku'] == barcode) {
          await _addProduct(product, selectedVariant: variant);
          return;
        }
      }
    }
    _message('No product found for barcode $barcode.');
  }

  Future<void> _lookupLoyalty() async {
    if (!_hasLoyalty) return;
    final query = _loyaltySearch.text.trim();
    if (query.isEmpty) return;
    if (!_requireOnlineAction()) return;
    try {
      final result = await _api.get(
        'loyalty/customers',
        queryParameters: {'search': query},
      );
      if (!context.mounted) return;
      final customers = result['customers'];
      setState(
        () => _customerMatches = customers is List
            ? customers
                  .whereType<Map>()
                  .map((row) => Map<String, dynamic>.from(row))
                  .toList()
            : [],
      );
    } on DioException catch (error) {
      _message(
        isNetworkFailure(error)
            ? requiresInternetConnectionMessage
            : _serverMessage(error),
      );
    }
  }

  Future<void> _lookupPointsCustomer() async {
    final query = _pointsSearch.text.trim();
    if (query.isEmpty) return;
    try {
      final matches = await _db.pointsCustomers(search: query);
      if (!context.mounted) return;
      setState(() => _pointsCustomerMatches = matches);
    } catch (error) {
      if (!context.mounted) return;
      _message('Could not search points members: $error');
    }
  }

  Future<bool> _syncPointsAdjustment(Map<String, dynamic> adjustment) async {
    final customerId = '${adjustment['customer_id'] ?? ''}';
    final adjustmentId = '${adjustment['adjustment_id'] ?? ''}';
    final pointsDelta = adjustment['points_delta'];
    final reason = '${adjustment['reason'] ?? ''}'.trim();
    final authorizerValue = adjustment['authorized_by'];
    if (customerId.isEmpty ||
        adjustmentId.isEmpty ||
        pointsDelta is! int ||
        pointsDelta == 0 ||
        reason.isEmpty ||
        authorizerValue is! Map) {
      _message('Points adjustment details are incomplete.');
      return false;
    }
    final authorizer = Map<String, dynamic>.from(authorizerValue);
    try {
      final synced = await runOnlineOnlyAction<bool>(
        available: canRunOnlineAction(online: _online, localMode: _localMode),
        onMessage: _message,
        action: () async {
          final customers = await _db.pointsCustomers();
          final matches = customers.where(
            (customer) => '${customer['id']}' == customerId,
          );
          if (matches.isEmpty) {
            throw StateError('Points member was not found.');
          }
          final customer = matches.first;
          final balance = (customer['points_balance'] as num?)?.toInt() ?? 0;
          final balanceAfter = balance + pointsDelta;
          if (balanceAfter < 0) {
            throw StateError(
              'Points adjustment cannot make the balance negative.',
            );
          }
          final response = await _api.syncLoyaltyPoints([
            {
              'event_key': 'loyalty:adjust:$adjustmentId',
              'customer_id': customerId,
              'transaction_type': 'MANUAL_ADJUST',
              'points_delta': pointsDelta,
              'balance_after': balanceAfter,
              'customer_name': customer['name'],
              'customer_phone': customer['phone'],
              'authorized_by_user_id': authorizer['id'],
              'authorized_by_role': authorizer['role'],
              'reason': reason,
            },
          ]);
          final failure = _batchSyncFailure(
            response,
            requested: 1,
            action: 'points adjustment',
          );
          if (failure != null) throw StateError(failure);
          await _db.adjustCustomerLoyaltyPoints(
            customerId: customerId,
            adjustmentId: adjustmentId,
            pointsDelta: pointsDelta,
            authorizedBy: authorizer,
            reason: reason,
          );
          await _db.markLoyaltyPointTransactionsSynced([
            'loyalty:adjust:$adjustmentId',
          ]);
          return true;
        },
      );
      return synced ?? false;
    } on DioException catch (error) {
      if (!context.mounted) return false;
      _message(_serverMessage(error));
      return false;
    } on StateError catch (error) {
      if (!context.mounted) return false;
      _message(error.message);
      return false;
    } on DatabaseException catch (error) {
      if (!context.mounted) return false;
      _message('Points adjustment could not be saved locally: $error');
      return false;
    }
  }

  Future<void> _adjustSelectedPoints() async {
    final customer = _pointsCustomer;
    if (customer == null) return;
    if (!_requireOnlineAction()) return;
    final pin = await _requestPin('Owner / Manager PIN to adjust points');
    if (!mounted || pin == null) return;
    final authorizer = await _verifyPin(pin, adminOnly: true);
    if (!mounted || authorizer == null) {
      if (mounted) _message('Owner / Manager PIN not recognized.');
      return;
    }

    final form = GlobalKey<FormState>();
    final points = TextEditingController();
    final reason = TextEditingController();
    final adjustment = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Adjust points · ${customer['name']}'),
        content: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: points,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Points change (+ or -)',
                ),
                validator: (value) {
                  final parsed = int.tryParse(value?.trim() ?? '');
                  return parsed == null || parsed == 0
                      ? 'Enter a non-zero whole number'
                      : null;
                },
              ),
              TextFormField(
                controller: reason,
                decoration: const InputDecoration(labelText: 'Reason'),
                validator: (value) => value == null || value.trim().isEmpty
                    ? 'A reason is required'
                    : null,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (!form.currentState!.validate()) return;
              Navigator.pop(dialogContext, {
                'points_delta': int.parse(points.text.trim()),
                'reason': reason.text.trim(),
              });
            },
            child: const Text('Submit adjustment'),
          ),
        ],
      ),
    );
    points.dispose();
    reason.dispose();
    if (!context.mounted || adjustment == null) return;
    final synced = await _syncPointsAdjustment({
      'customer_id': customer['id'],
      'adjustment_id': const Uuid().v4(),
      'points_delta': adjustment['points_delta'],
      'reason': adjustment['reason'],
      'authorized_by': authorizer,
    });
    if (synced && context.mounted) {
      _message('Points adjustment synced.');
      await _refresh();
    }
  }

  Future<void> _addPointsCustomer() async {
    if (!_requireOnlineAction()) return;
    final name = TextEditingController();
    final phone = TextEditingController(text: _pointsSearch.text.trim());
    final memberCode = TextEditingController();
    final form = GlobalKey<FormState>();
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Add points member'),
        content: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: name,
                decoration: const InputDecoration(labelText: 'Name'),
                validator: (value) => value == null || value.trim().isEmpty
                    ? 'Name is required'
                    : null,
              ),
              TextField(
                controller: phone,
                decoration: const InputDecoration(
                  labelText: 'Phone (optional)',
                ),
              ),
              TextField(
                controller: memberCode,
                decoration: const InputDecoration(
                  labelText: 'Member code (optional)',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(dialogContext, form.currentState!.validate()),
            child: const Text('Add member'),
          ),
        ],
      ),
    );
    if (!context.mounted) {
      name.dispose();
      phone.dispose();
      memberCode.dispose();
      return;
    }
    if (accepted != true) {
      name.dispose();
      phone.dispose();
      memberCode.dispose();
      return;
    }
    try {
      final customer = await _db.savePointsCustomer(
        name: name.text,
        phone: phone.text,
        memberCode: memberCode.text,
      );
      if (!context.mounted) return;
      setState(() {
        _pointsCustomer = customer;
        _pointsCustomerMatches = [];
        _pointsSearch.clear();
      });
      _message(
        'Points member saved locally; the server record is created with the first points transaction.',
      );
    } catch (error) {
      if (!context.mounted) return;
      _message('Points member could not be saved: $error');
    } finally {
      name.dispose();
      phone.dispose();
      memberCode.dispose();
    }
  }

  Future<void> _quickAddCustomer() async {
    if (!_requireOnlineAction()) return;
    final form = GlobalKey<FormState>();
    final name = TextEditingController();
    final phone = TextEditingController(text: _loyaltySearch.text);
    var consent = false;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Add loyalty member'),
          content: Form(
            key: form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: name,
                  decoration: const InputDecoration(labelText: 'Full name'),
                  validator: (value) =>
                      value == null || value.trim().isEmpty ? 'Required' : null,
                ),
                TextFormField(
                  controller: phone,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(labelText: '09XXXXXXXXX'),
                  validator: (value) =>
                      value != null && RegExp(r'^09\d{9}$').hasMatch(value)
                      ? null
                      : 'Enter a valid PH mobile number',
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: consent,
                  title: const Text(
                    'I have the member’s consent to process their data (RA 10173).',
                  ),
                  onChanged: (value) =>
                      setDialogState(() => consent = value ?? false),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(
                context,
                form.currentState!.validate() && consent,
              ),
              child: const Text('Add member'),
            ),
          ],
        ),
      ),
    );
    if (!context.mounted) {
      name.dispose();
      phone.dispose();
      return;
    }
    final memberName = name.text.trim();
    final memberPhone = phone.text.trim();
    name.dispose();
    phone.dispose();
    if (accepted != true) return;
    if (!_requireOnlineAction()) return;
    try {
      final response = await _api.post(
        'loyalty/customers',
        data: {
          'name': memberName,
          'phone': memberPhone,
          'privacy_consent': true,
        },
      );
      if (!context.mounted) return;
      final customer = response['customer'];
      if (customer is Map) {
        final savedCustomer = Map<String, dynamic>.from(customer);
        await _db.upsertLoyaltyCustomer(savedCustomer);
        if (!context.mounted) return;
        setState(() => _customer = savedCustomer);
      }
    } on DioException catch (error) {
      _message(
        isNetworkFailure(error)
            ? requiresInternetConnectionMessage
            : _serverMessage(error),
      );
    }
  }

  Future<bool> _replaceActiveCartDiscount(String nextPolicy) async {
    final activePolicy = _seniorPwd
        ? 'Senior/PWD'
        : _loyaltyRedeem
        ? 'loyalty reward'
        : _cartDiscount != null
        ? 'store discount'
        : null;
    if (activePolicy == null) return true;
    final replace = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Replace cart discount?'),
        content: Text(
          '$activePolicy is already active. Replace it with $nextPolicy?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Keep current'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Replace'),
          ),
        ],
      ),
    );
    return context.mounted && replace == true;
  }

  Future<bool> _authorizeDiscount(
    _DiscountSpec spec,
    int amountCentavos,
  ) async {
    if (amountCentavos <= _discountPinThresholdCentavos) return true;
    final pin = await _requestPin('Owner / Manager PIN to apply discount');
    if (pin == null || !context.mounted) return false;
    final manager = await _verifyPin(pin, adminOnly: true);
    if (!context.mounted) return false;
    if (manager == null) {
      _message('Owner / Manager PIN not recognized. Discount was not applied.');
      return false;
    }
    setState(() {
      _discountAuthorization = {
        'authorized_by_user_id': '${manager['id'] ?? ''}',
        'authorized_by_role': '${manager['role'] ?? ''}',
        'authorized_at': DateTime.now().toUtc().toIso8601String(),
        'discount_reason': spec.reason,
      };
    });
    return true;
  }

  Future<void> _applyCartDiscount({VoidCallback? onChanged}) async {
    if (_cart.isEmpty) return;
    final spec = await showDialog<_DiscountSpec>(
      context: context,
      builder: (_) => const _DiscountDialog(title: 'Cart discount'),
    );
    if (!context.mounted || spec == null) return;
    final discountBase = _cart.values.fold<int>(0, (sum, line) {
      final gross = _lineGrossCentavos(line);
      return sum + gross - _lineDiscountCentavos(line, gross);
    });
    final discount = _discountCentavos(discountBase, spec);
    if (discount <= 0 ||
        (spec.kind == _DiscountKind.fixed &&
            accounting.centsFromPesos(spec.value) > discountBase)) {
      _message(
        'Cart discount must be greater than zero and cannot exceed the remaining subtotal.',
      );
      return;
    }
    if (!await _replaceActiveCartDiscount('store discount') ||
        !context.mounted) {
      return;
    }
    if (!await _authorizeDiscount(spec, discount) || !context.mounted) return;
    setState(() {
      _seniorPwd = false;
      _scPwdId = null;
      _scPwdName = null;
      _loyaltyRedeem = false;
      _cartDiscount = spec;
    });
    onChanged?.call();
  }

  Future<void> _editLineDiscount(
    _CartLine line, {
    VoidCallback? onChanged,
  }) async {
    final spec = await showDialog<_DiscountSpec>(
      context: context,
      builder: (_) => const _DiscountDialog(title: 'Line discount'),
    );
    if (!context.mounted || spec == null) return;
    final gross = _lineGrossCentavos(line);
    final discount = _discountCentavos(gross, spec);
    if (discount <= 0 ||
        (spec.kind == _DiscountKind.fixed &&
            accounting.centsFromPesos(spec.value) > gross)) {
      _message(
        'Line discount must be greater than zero and cannot exceed the line total.',
      );
      return;
    }
    if (!await _authorizeDiscount(spec, discount) || !context.mounted) return;
    setState(() => line.discount = spec);
    onChanged?.call();
  }

  Future<void> _editCartLineNote(
    _CartLine line, {
    VoidCallback? onChanged,
  }) async {
    final note = await showDialog<String>(
      context: context,
      builder: (_) => _CartLineNoteDialog(initialValue: line.itemNote ?? ''),
    );
    if (!mounted || note == null) return;
    setState(() => line.itemNote = note.isEmpty ? null : note);
    onChanged?.call();
  }

  Future<void> _editCartLineModifiers(
    _CartLine line, {
    VoidCallback? onChanged,
  }) async {
    final rawModifiers = line.product['modifiers'];
    final options = rawModifiers is List
        ? rawModifiers.whereType<Map>().map(Map<String, dynamic>.from).toList()
        : <Map<String, dynamic>>[];
    if (options.isEmpty) return;
    String keyFor(Map<String, dynamic> value) =>
        '${value['id'] ?? value['name'] ?? ''}';
    final selected = <String>{
      for (final modifier in line.modifiers) keyFor(modifier),
    };
    final modifiers = await showModalBottomSheet<List<Map<String, dynamic>>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Customize modifiers',
                  style: Theme.of(sheetContext).textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(sheetContext).height * .55,
                  ),
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final modifier in options)
                        CheckboxListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text('${modifier['name'] ?? 'Modifier'}'),
                          subtitle: _number(modifier['additional_price']) > 0
                              ? Text(
                                  '+${_money(_number(modifier['additional_price']))}',
                                )
                              : null,
                          value: selected.contains(keyFor(modifier)),
                          onChanged: (enabled) => setSheetState(() {
                            final key = keyFor(modifier);
                            if (enabled == true) {
                              selected.add(key);
                            } else {
                              selected.remove(key);
                            }
                          }),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                FilledButton(
                  onPressed: () => Navigator.pop(sheetContext, [
                    for (final modifier in options)
                      if (selected.contains(keyFor(modifier)))
                        {
                          'id': modifier['id'],
                          'name': modifier['name'],
                          'additional_price': modifier['additional_price'],
                        },
                  ]),
                  child: const Text('Save modifiers'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (!mounted || modifiers == null) return;
    setState(() {
      line.modifiers
        ..clear()
        ..addAll(modifiers);
    });
    onChanged?.call();
  }

  void _removeLineDiscount(_CartLine line, {VoidCallback? onChanged}) {
    setState(() => line.discount = null);
    onChanged?.call();
  }

  Future<void> _toggleSeniorPwd(bool enabled, {VoidCallback? onChanged}) async {
    if (!enabled) {
      setState(() {
        _seniorPwd = false;
        _scPwdId = null;
        _scPwdName = null;
      });
      onChanged?.call();
      return;
    }
    if (!await _replaceActiveCartDiscount('Senior/PWD discount') || !mounted) {
      return;
    }
    final identity = await showDialog<_ScPwdIdentity>(
      context: context,
      builder: (_) => const _ScPwdIdentityDialog(),
    );
    if (!mounted || identity == null) return;
    setState(() {
      _cartDiscount = null;
      _loyaltyRedeem = false;
      _seniorPwd = true;
      _scPwdId = identity.id;
      _scPwdName = identity.name;
    });
    onChanged?.call();
  }

  Future<void> _toggleLoyaltyRedeem(
    bool enabled, {
    VoidCallback? onChanged,
  }) async {
    if (enabled) {
      if (_number(_customer?['stamps_balance']) <
          _number(_loyaltyProgram?['stamps_required'])) {
        _message('Not enough stamps to redeem a reward.');
        return;
      }
      if (!await _replaceActiveCartDiscount('loyalty reward') ||
          !context.mounted) {
        return;
      }
    }
    setState(() {
      if (enabled) {
        _cartDiscount = null;
        _seniorPwd = false;
        _scPwdId = null;
        _scPwdName = null;
      }
      _loyaltyRedeem = enabled;
    });
    onChanged?.call();
  }

  Future<void> _removeCartDiscount({VoidCallback? onChanged}) async {
    setState(() {
      _cartDiscount = null;
      _discountAuthorization = null;
    });
    onChanged?.call();
  }

  Future<void> _checkout() async {
    if (_cart.isEmpty) return;
    if (_shift == null) {
      _message('Start a cashier shift before checkout.');
      return;
    }
    if (!_allowNegativeStock) {
      for (final line in _cart.values) {
        if (line.product['track_inventory'] == true &&
            _cartQuantityForProduct(line.product['id'] as int) >
                _number(line.product['stock_qty'])) {
          _message('${line.product['name']}: insufficient stock to check out.');
          return;
        }
      }
    }
    if (_vatRegistered && !_localMode) {
      final missingTaxCategory = _cart.values.any((line) {
        final category = line.product['tax_category'];
        return category != 'standard' &&
            category != 'exempt' &&
            category != 'zero_rated';
      });
      if (missingTaxCategory) {
        _message(
          'Checkout blocked: every item in a VAT-registered cloud store must have a tax category.',
        );
        return;
      }
    }
    final amounts = _cartAmounts();
    final subtotal = amounts.subtotal;
    final loyaltyDiscount = _loyaltyRedeem ? _rewardDiscount() : 0.0;
    if (_loyaltyRedeem && loyaltyDiscount <= 0) {
      _message(
        'Add an eligible item and select a valid loyalty reward before checkout.',
      );
      return;
    }
    final discount = amounts.discount;
    final total = amounts.total;
    final redeemText = _redeemPoints.text.trim();
    final redeemPoints = redeemText.isEmpty ? 0 : int.tryParse(redeemText);
    if (redeemPoints == null || redeemPoints < 0) {
      _message('Enter a whole, non-negative points amount.');
      return;
    }
    if (redeemPoints > 0 &&
        (_pointsCustomer == null ||
            redeemPoints > _number(_pointsCustomer?['points_balance']) ||
            !_pointsLoyaltyEnabled)) {
      _message('Select an eligible member with enough points to redeem.');
      return;
    }
    final redeemValuePerPoint = _number(
      _storeSettings['loyalty_redeem_centavos_per_point'],
    ).round();
    final loyaltyCreditCentavos = redeemPoints * redeemValuePerPoint;
    if (redeemPoints > 0 &&
        (redeemValuePerPoint <= 0 ||
            loyaltyCreditCentavos > accounting.centsFromPesos(total))) {
      _message('The selected points exceed the sale total.');
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    final payment = await showModalBottomSheet<_PaymentResult>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _CheckoutSheet(
        total: total,
        tax: amounts.tax,
        loyaltyCreditCentavos: loyaltyCreditCentavos,
        bankTransferEnabled: _paymentMethodEnabled('bank_transfer'),
        gcashQr: _storeSettings['gcash_qr_blob'] is Uint8List
            ? _storeSettings['gcash_qr_blob'] as Uint8List
            : null,
        mayaQr: _storeSettings['maya_qr_blob'] is Uint8List
            ? _storeSettings['maya_qr_blob'] as Uint8List
            : null,
      ),
    );
    if (!context.mounted) return;
    if (payment == null) return;
    final now = DateTime.now().toIso8601String();
    final businessDayId = _businessDayId;
    final businessDate = '${_day?['business_date'] ?? now.substring(0, 10)}';
    final numbers = await _db.allocateReceiptNumbers(
      businessDayId: businessDayId,
      businessDate: businessDate,
      prefix: '${_settings['receipt_prefix'] ?? 'SI'}',
    );
    if (!context.mounted) return;
    final saleId = const Uuid().v4();
    final lineItems = <Map<String, dynamic>>[];
    final inventory = <int, double>{};
    final cartLines = _cart.values.toList();
    for (var index = 0; index < cartLines.length; index++) {
      final line = cartLines[index];
      final product = line.product;
      final price = _linePrice(line);
      final lineTotal = (price * line.quantity * 100).round() / 100;
      final accountingLine = amounts.tax.lineBreakdowns[index];
      final productId = product['id'];
      if (!line.isOpenPrice && productId is int) {
        inventory[productId] = (inventory[productId] ?? 0) + line.quantity;
      }
      lineItems.add({
        'uuid': line.uuid,
        'product_id': line.isOpenPrice ? null : productId,
        'product_variant_id': line.variant?['id'],
        'is_open_price': line.isOpenPrice,
        'product_name': product['name'],
        'variant_name': line.variant?['name'],
        'modifiers_json': line.modifiers.isEmpty ? null : line.modifiers,
        'quantity': line.quantity,
        'gross_centavos': accountingLine.grossCents,
        'line_discount_centavos': accountingLine.lineDiscountCents,
        'allocated_cart_discount_centavos':
            accountingLine.allocatedCartDiscountCents,
        'sc_pwd_discount_centavos': accountingLine.scPwdDiscountCents,
        'vat_exempt_centavos': accountingLine.vatExemptCents,
        'vat_amount_centavos': accountingLine.vatCents,
        'net_centavos': accountingLine.netCents,
        'is_sc_pwd_eligible': line.scPwdEligible,
        'line_discount_reason': line.discount?.reason,
        'unit_cost': line.variant?['cost_price'] ?? product['cost_price'],
        'unit_cost_centavos':
            (line.variant?['cost_price'] ?? product['cost_price']) is num
            ? accounting.centsFromPesos(
                (line.variant?['cost_price'] ?? product['cost_price']) as num,
              )
            : null,
        'unit_price': price,
        'line_total': lineTotal,
        'assigned_staff_id': line.assignedStaffId,
        'service_status': _isService ? 'pending' : null,
        'item_note': line.itemNote,
        'unit_name': product['unit_name'],
        'batch_number': line.batchNumber ?? product['batch_number'],
        'expiry_date': line.expiryDate ?? product['expiry_date'],
      });
    }
    final totalCentavos = accounting.centsFromPesos(total);
    final paymentAllocations = accounting.allocatePayments(
      saleId: saleId,
      totalCents: totalCentavos,
      payments: [
        for (final leg in payment.legs)
          accounting.PaymentInput(
            id: leg.id,
            method: leg.method,
            tenderedCents: leg.tenderedCentavos,
          ),
      ],
    );
    final paymentRows = [
      for (var index = 0; index < paymentAllocations.length; index++)
        {
          'payment_id': paymentAllocations[index].paymentId,
          'uuid': paymentAllocations[index].paymentId,
          'method': accounting.paymentMethodApiCode(
            paymentAllocations[index].method,
          ),
          'amount': accounting.pesosFromCents(
            paymentAllocations[index].appliedCents,
          ),
          'amount_tendered': accounting.pesosFromCents(
            paymentAllocations[index].tenderedCents,
          ),
          'change_amount': accounting.pesosFromCents(
            paymentAllocations[index].changeGivenCents,
          ),
          'applied_centavos': paymentAllocations[index].appliedCents,
          'tendered_centavos': paymentAllocations[index].tenderedCents,
          'change_centavos': paymentAllocations[index].changeGivenCents,
          'reference_number': payment.legs[index].reference,
          'paid_at': now,
        },
    ];
    final paymentBreakdown = <String, Map<String, dynamic>>{};
    for (final row in paymentRows) {
      final method = '${row['method']}';
      final summary = paymentBreakdown.putIfAbsent(
        method,
        () => {'method': method, 'amount': 0.0, 'count': 0},
      );
      summary['amount'] =
          (summary['amount'] as double) + _number(row['amount']);
      summary['count'] = (summary['count'] as int) + 1;
    }
    final lineDiscountCentavos = amounts.tax.lineBreakdowns.fold<int>(
      0,
      (sum, line) => sum + line.lineDiscountCents,
    );
    final allocatedDiscountCentavos = amounts.tax.lineBreakdowns.fold<int>(
      0,
      (sum, line) => sum + line.allocatedCartDiscountCents,
    );
    final scPwdDiscountCentavos = amounts.tax.lineBreakdowns.fold<int>(
      0,
      (sum, line) => sum + line.scPwdDiscountCents,
    );
    final discountReason = _activeDiscountReason();
    final taxRegimeCode = switch (_taxRegime) {
      accounting.TaxRegime.vatRegistered => 'VAT_REGISTERED',
      accounting.TaxRegime.nonVat => 'NON_VAT',
      accounting.TaxRegime.percentageTax => 'PERCENTAGE_TAX',
    };
    final sale = <String, dynamic>{
      'client_sale_id': saleId,
      'store_uuid': _localMode ? null : _remoteStoreUuid,
      'shift_uuid': _shift!['uuid'],
      'order_number': numbers.receiptNumber,
      'subtotal': subtotal,
      'discount_amount': discount,
      'discount_reason': discountReason,
      'tax_regime': taxRegimeCode,
      'gross_centavos': accounting.centsFromPesos(subtotal),
      'line_discount_centavos': lineDiscountCentavos,
      'allocated_cart_discount_centavos': allocatedDiscountCentavos,
      'sc_pwd_discount_centavos': scPwdDiscountCentavos,
      'vat_exempt_centavos': accounting.centsFromPesos(
        amounts.tax.vatExemptSalesTotal,
      ),
      'vat_amount_centavos': accounting.centsFromPesos(amounts.tax.vatAmount),
      'net_centavos': totalCentavos,
      'sc_pwd_id': _scPwdId,
      'sc_pwd_name': _scPwdName,
      'discount_authorized_by_user_id':
          _discountAuthorization?['authorized_by_user_id'],
      'discount_authorized_by_role':
          _discountAuthorization?['authorized_by_role'],
      'discount_authorized_at': _discountAuthorization?['authorized_at'],
      'accountant_review_required': amounts.tax.accountantReviewRequired,
      'order_type': _isRestaurant ? _orderType : null,
      'table_label': _isRestaurant && _orderType == 'dine_in'
          ? _tableLabel
          : null,
      'grand_total': total,
      'total_cost': lineItems.fold<double>(
        0,
        (sum, line) =>
            sum + _number(line['unit_cost']) * _number(line['quantity']),
      ),
      'sold_at': now,
      'status': 'completed',
      'offline_queued': true,
      'customer_id': _customer?['id'],
      'loyalty_points_customer_id': _pointsCustomer?['id'],
      'loyalty_redeem_points': redeemPoints,
      'customer_snapshot': null,
      'loyalty_redeem': _loyaltyRedeem,
      'loyalty_discount_php': loyaltyDiscount,
      'loyalty_reward_item_uuid':
          _loyaltyRedeem && _loyaltyProgram?['reward_type'] == 'free_item'
          ? _qualifyingRewardLine()?.uuid
          : null,
      'sale_items': lineItems,
      'payments': paymentRows,
    };

    final localReceipt = <String, dynamic>{
      'client_sale_id': saleId,
      'receipt_no': numbers.receiptNumber,
      'daily_order_no': numbers.dailyOrderNumber,
      'business_day_id': businessDayId,
      ...amounts.tax.toJson(),
      'tax_snapshot': amounts.tax.toJson(),
      'tax_regime': taxRegimeCode,
      'gross_centavos': sale['gross_centavos'],
      'line_discount_centavos': lineDiscountCentavos,
      'allocated_cart_discount_centavos': allocatedDiscountCentavos,
      'sc_pwd_discount_centavos': scPwdDiscountCentavos,
      'vat_exempt_centavos': sale['vat_exempt_centavos'],
      'vat_amount_centavos': sale['vat_amount_centavos'],
      'net_centavos': totalCentavos,
      'sc_pwd_id': _scPwdId,
      'sc_pwd_name': _scPwdName,
      'discount_authorized_by_user_id':
          _discountAuthorization?['authorized_by_user_id'],
      'discount_authorized_by_role':
          _discountAuthorization?['authorized_by_role'],
      'discount_reason': discountReason,
      'sale': sale,
      'payment_breakdown': paymentBreakdown.values.toList(),
      'receipt_settings': _settings,
      'store_settings': _storeSettings,
      'reprint_count': 0,
    };
    try {
      await _db.enqueueSale(
        clientSaleId: saleId,
        shiftId: '${_shift!['uuid']}',
        sale: sale,
        receipt: localReceipt,
        inventoryQuantities: inventory,
        allowNegativeStock: _allowNegativeStock,
      );
      if (!context.mounted) return;
      if (_online && !_localMode) {
        try {
          final response = await syncQueuedSales(
            database: _db,
            api: _api,
            sales: [sale],
          );
          if (!context.mounted) return;
          final errors = response['errors'];
          if (errors is List && errors.isNotEmpty) {
            final item = errors.first;
            _message(
              item is Map
                  ? 'Sale remains safely queued: ${item['message']}'
                  : 'The sale was rejected by the server.',
            );
          } else if (await _db.pendingCount() > 0) {
            _message('Sale remains safely queued for later sync.');
          }
          await _syncPendingLoyaltyPoints();
        } on DioException catch (error) {
          _message(_salesSyncErrorMessage(error));
        }
      } else {
        _message('Offline-Queued');
      }
      if (!context.mounted) return;
      final receipt = await _db.receiptById(saleId) ?? localReceipt;
      if (!context.mounted) return;
      setState(() {
        _cart.clear();
        _seniorPwd = false;
        _loyaltyRedeem = false;
        _scPwdId = null;
        _scPwdName = null;
        _cartDiscount = null;
        _discountAuthorization = null;
        _customer = null;
        _redeemPoints.clear();
      });
      await _refresh();
      if (!mounted || !context.mounted) return;
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => ReceiptScreen(
            receipt: receipt,
            settings: {
              ..._settings,
              'store_logo_blob': _storeSettings['store_logo_blob'],
            },
            database: _db,
            storeSettings: _storeSettings,
            printerSettings: _storeSettings,
            printController: ref.read(posPrintControllerProvider),
            cloudMode: !_localMode,
            onlineActionsAvailable: () =>
                canRunOnlineAction(online: _online, localMode: _localMode),
            onVoidSale: _voidSale,
            onRefundSale: _refundSale,
          ),
        ),
      );
    } on DatabaseException catch (error) {
      _message('The sale could not be saved locally: $error');
    } on DioException catch (error) {
      _message(_serverMessage(error));
    } on StateError catch (error) {
      _message(error.message);
    }
  }

  Future<Map<String, dynamic>?> _voidSale(
    Map<String, dynamic> receipt,
    String reason,
    String pin,
  ) async {
    final saleValue = receipt['sale'];
    final sale = saleValue is Map
        ? Map<String, dynamic>.from(saleValue)
        : receipt;
    final clientSaleId =
        '${receipt['client_sale_id'] ?? sale['client_sale_id'] ?? ''}';
    if (clientSaleId.isEmpty) {
      _message(
        'This receipt cannot be voided because it has no local sale ID.',
      );
      return null;
    }
    final manager = await _verifyPin(pin, adminOnly: true);
    if (!context.mounted) return null;
    if (manager == null) {
      _message('Owner / Manager PIN not recognized.');
      return null;
    }
    try {
      var updated = await _db.voidReceipt(
        clientSaleId: clientSaleId,
        reason: reason,
        manager: manager,
      );
      if (!context.mounted) return null;
      if (_online && !_localMode) {
        final voidedSale = Map<String, dynamic>.from(updated['sale'] as Map)
          ..['client_sale_id'] = clientSaleId
          ..['authorized_by_user_id'] = manager['id']
          ..['authorized_by_role'] = manager['role']
          ..['authorized_at'] = updated['voided_at']
          ..['reason'] = updated['void_reason'];
        try {
          final response = await _api.syncSales([voidedSale]);
          if (!context.mounted) return null;
          await _db.markSynced(response);
          if (!context.mounted) return null;
          final errors = response['errors'];
          final stillPending = (await _db.pendingSales()).any(
            (queuedSale) => queuedSale['client_sale_id'] == clientSaleId,
          );
          if (!context.mounted) return null;
          if (errors is List && errors.isNotEmpty) {
            final first = errors.first;
            _message(
              first is Map
                  ? 'Sale voided locally; sync pending: ${first['message']}'
                  : 'Sale voided locally; cloud sync remains pending.',
            );
          } else if (stillPending) {
            _message('Sale voided locally; cloud sync is still pending.');
          } else {
            _message('Sale voided and synced.');
          }
          updated = await _db.receiptById(clientSaleId) ?? updated;
          if (!context.mounted) return null;
        } on DioException catch (error) {
          if (!context.mounted) return null;
          _message(
            'Sale voided locally; sync pending: ${_serverMessage(error)}',
          );
        }
      } else {
        _message('Sale voided locally; cloud sync is pending.');
      }
      await _refresh();
      await _syncPendingLoyaltyPoints();
      if (!context.mounted) return null;
      return updated;
    } on StateError catch (error) {
      if (!context.mounted) return null;
      _message(error.message);
      return null;
    } on DatabaseException catch (error) {
      if (!context.mounted) return null;
      _message('Sale could not be voided locally: $error');
      return null;
    }
  }

  Future<Map<String, dynamic>?> _refundSale(
    Map<String, dynamic> receipt,
    Map<String, dynamic> request,
    String pin,
  ) async {
    if (!_requireOnlineAction()) return null;
    final saleValue = receipt['sale'];
    final sale = saleValue is Map
        ? Map<String, dynamic>.from(saleValue)
        : receipt;
    final saleId =
        '${receipt['client_sale_id'] ?? sale['client_sale_id'] ?? ''}';
    final refundId = '${request['refundId'] ?? ''}';
    final items = request['items'];
    final settlements = request['settlements'];
    if (saleId.isEmpty ||
        refundId.isEmpty ||
        items is! List ||
        settlements is! List) {
      _message('This refund request is incomplete.');
      return null;
    }
    final manager = await _verifyPin(pin, adminOnly: true);
    if (!context.mounted) return null;
    if (manager == null) {
      _message('Owner / Manager PIN not recognized.');
      return null;
    }
    final managerId = manager['id'];
    final reason = '${request['reason'] ?? ''}'.trim();
    if (managerId is! int || reason.isEmpty) {
      _message('This refund request is incomplete.');
      return null;
    }
    final shiftId = _shift?['uuid']?.toString();
    if (shiftId == null || shiftId.isEmpty) {
      _message('An open shift is required to record a refund.');
      return null;
    }
    try {
      final localItems = items
          .whereType<Map>()
          .map((line) => Map<String, dynamic>.from(line))
          .toList();
      final localSettlements = settlements
          .whereType<Map>()
          .map((settlement) => Map<String, dynamic>.from(settlement))
          .toList();
      final originalLines = sale['sale_items'] is List
          ? (sale['sale_items'] as List).whereType<Map>().toList()
          : const <Map>[];
      final wireItems = localItems.map((line) {
        final saleItemId = '${line['saleItemId'] ?? ''}';
        final original = originalLines.cast<Map?>().firstWhere(
          (candidate) =>
              '${candidate?['uuid'] ?? candidate?['id'] ?? ''}' == saleItemId,
          orElse: () => null,
        );
        final productId = original?['product_id'];
        final wireItem = <String, dynamic>{
          'sale_item_id': saleItemId,
          'quantity': line['quantity'],
          'refund_amount_centavos': line['refundAmountCentavos'],
          'stock_disposition': line['stockDisposition'],
        };
        if (productId != null) wireItem['product_id'] = productId;
        final variantId = original?['product_variant_id'];
        if (variantId != null) wireItem['variant_id'] = variantId;
        if (original?['is_open_price'] == true) {
          wireItem['is_open_price'] = true;
        }
        return wireItem;
      }).toList();
      final wireSettlements = localSettlements
          .map(
            (settlement) => {
              'id': settlement['id'],
              'refund_method': settlement['method'],
              'amount_centavos': settlement['amountCentavos'],
              'settlement_state': settlement['state'],
            },
          )
          .toList();
      final totalRefundCentavos = localItems.fold<int>(
        0,
        (sum, line) =>
            sum + ((line['refundAmountCentavos'] as num?)?.toInt() ?? 0),
      );
      final refundPayload = serializeMobileRefundPayload(
        id: refundId,
        originalSaleId: saleId,
        refundShiftId: shiftId,
        totalRefundCentavos: totalRefundCentavos,
        reason: reason,
        authorizedByUserId: managerId,
        authorizedByRole: '${manager['role'] ?? ''}',
        items: wireItems,
        settlements: wireSettlements,
      );
      final result = await runOnlineOnlyAction<Map<String, dynamic>>(
        available: canRunOnlineAction(online: _online, localMode: _localMode),
        onMessage: _message,
        action: () async {
          final response = await _api.syncRefunds([refundPayload]);
          final failure = _batchSyncFailure(
            response,
            requested: 1,
            action: 'refund',
          );
          if (failure != null) throw StateError(failure);
          return _db.createSaleRefund(
            refundId: refundId,
            originalSaleId: saleId,
            refundShiftId: shiftId,
            reason: reason,
            authorizedBy: manager,
            items: localItems,
            settlements: localSettlements,
          );
        },
      );
      if (!context.mounted) return null;
      if (result == null) return null;
      await _refresh();
      if (!context.mounted) return null;
      _message(
        'Refund recorded: PHP ${(_number(result['total_refund_centavos']) / 100).toStringAsFixed(2)}.',
      );
      await _syncPendingLoyaltyPoints();
      return result;
    } on StateError catch (error) {
      if (!context.mounted) return null;
      _message(error.message);
      return null;
    } on DatabaseException catch (error) {
      if (!context.mounted) return null;
      _message('Refund could not be saved locally: $error');
      return null;
    } on DioException catch (error) {
      if (!context.mounted) return null;
      _message(_serverMessage(error));
      return null;
    }
  }

  double _price(Map<String, dynamic> product) =>
      _number(product['selling_price']);
  double _linePrice(_CartLine line) {
    final modifierPrice = line.modifiers.fold<double>(
      0,
      (sum, modifier) => sum + _number(modifier['additional_price']),
    );
    return _number(
          line.variant?['selling_price'] ?? line.product['selling_price'],
        ) +
        modifierPrice;
  }

  _CartLine? _qualifyingRewardLine() {
    final qualifying = _loyaltyProgram?['qualifying_category_ids'];
    final eligible = _cart.values.where((line) {
      if (qualifying is! List) return true;
      return qualifying.contains(line.product['category_id']);
    }).toList();
    if (eligible.isEmpty) return null;
    eligible.sort((a, b) => _linePrice(a).compareTo(_linePrice(b)));
    return eligible.first;
  }

  double _rewardDiscount() {
    final required = _number(_loyaltyProgram?['stamps_required']);
    if (_customer == null || _number(_customer?['stamps_balance']) < required) {
      return 0;
    }
    if (_loyaltyProgram?['reward_type'] == 'free_item') {
      final item = _qualifyingRewardLine();
      return item == null ? 0 : _linePrice(item) * item.quantity;
    }
    return _number(_loyaltyProgram?['reward_value']);
  }

  double _number(dynamic value) =>
      value is num ? value.toDouble() : double.tryParse('$value') ?? 0;

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final width = MediaQuery.sizeOf(context).width;
    final showStatusInHeader = width >= 720;
    final phoneLayout = width < 600;
    final usePrimaryRail = width >= 600 && !_locked;
    final extendedRail = width >= 900;
    final useLocalDrawerViews = _localMode || !_online;
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.f2): _focusProductSearch,
        const SingleActivator(LogicalKeyboardKey.f3): _browseCatalog,
        const SingleActivator(LogicalKeyboardKey.f4): _shortcutParkOrder,
        const SingleActivator(LogicalKeyboardKey.f8): _shortcutCheckout,
      },
      child: Focus(
        autofocus: true,
        child: PopScope<void>(
          canPop: _canSystemPop,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) unawaited(_handleSystemBack());
          },
          child: Scaffold(
            key: _scaffoldKey,
            onDrawerChanged: (open) {
              if (_drawerOpen != open) setState(() => _drawerOpen = open);
            },
            drawerEnableOpenDragGesture: !_locked,
            drawer: _locked
                ? null
                : Drawer(
                    child: SafeArea(
                      child: ListView(
                        padding: EdgeInsets.zero,
                        children: [
                          DrawerHeader(
                            child: Align(
                              alignment: Alignment.bottomLeft,
                              child: Text(
                                _activeStoreName,
                                style: Theme.of(context).textTheme.titleLarge,
                              ),
                            ),
                          ),
                          ListTile(
                            leading: const Icon(Icons.receipt_long_outlined),
                            title: const Text('Receipts'),
                            onTap: () {
                              Navigator.of(context).pop();
                              setState(() => _tab = 1);
                            },
                          ),
                          if (_isManagerSession) ...[
                            ListTile(
                              leading: const Icon(
                                Icons.store_mall_directory_outlined,
                              ),
                              title: const Text('Store Backoffice'),
                              subtitle: const Text('Native tools and settings'),
                              onTap: () {
                                Navigator.of(context).pop();
                                _openLocalBackoffice();
                              },
                            ),
                            if (_canOpenWebAdminPortal)
                              ListTile(
                                leading: const Icon(
                                  Icons.admin_panel_settings_outlined,
                                ),
                                title: const Text('Web Admin Portal'),
                                subtitle: const Text('Open Web Dashboard'),
                                onTap: () {
                                  Navigator.of(context).pop();
                                  _openAdminPortal('/dashboard');
                                },
                              ),
                            if (useLocalDrawerViews)
                              for (final item in const [
                                (
                                  'Products',
                                  '/products',
                                  Icons.inventory_2_outlined,
                                ),
                                (
                                  'Inventory',
                                  '/inventory',
                                  Icons.warehouse_outlined,
                                ),
                                (
                                  'Reports',
                                  '/reports',
                                  Icons.assessment_outlined,
                                ),
                              ])
                                ListTile(
                                  leading: Icon(item.$3),
                                  title: Text(item.$1),
                                  onTap: () =>
                                      _selectAdminTarget(context, item.$2),
                                ),
                          ] else
                            ListTile(
                              leading: const Icon(Icons.admin_panel_settings),
                              title: const Text('Manager / Owner Tools'),
                              subtitle: const Text('PIN required'),
                              onTap: () {
                                Navigator.of(context).pop();
                                _openLocalBackoffice();
                              },
                            ),
                          const Divider(),
                          ListTile(
                            leading: const Icon(Icons.logout),
                            title: const Text('Sign out'),
                            onTap: () {
                              Navigator.of(context).pop();
                              _logout();
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
            appBar: AppBar(
              automaticallyImplyLeading: !_locked,
              title: Row(
                children: [
                  if (_storeSettings['store_logo_blob'] is Uint8List) ...[
                    ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: Image.memory(
                        _storeSettings['store_logo_blob'] as Uint8List,
                        width: 34,
                        height: 34,
                        fit: BoxFit.contain,
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Flexible(
                    child: Text(
                      _activeStoreName,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (showStatusInHeader && !_locked) ...[
                    const SizedBox(width: 12),
                    Expanded(child: _statusBar(compact: true)),
                  ],
                ],
              ),
              actions: _locked
                  ? const []
                  : [
                      if (!_localMode &&
                          _authorizedRemoteStores.length > 1 &&
                          !phoneLayout)
                        IconButton(
                          tooltip: _shift == null ? 'Switch store' : 'Close the active shift before switching stores',
                          onPressed: _switchRemoteStore,
                          icon: const Icon(Icons.storefront_outlined),
                        ),
                      if (_tab == 0 && _canUseCameraScanner)
                        IconButton(
                          tooltip: 'Scan barcode',
                          onPressed: _openScanner,
                          icon: const Icon(Icons.qr_code_scanner),
                        ),
                      IconButton(
                        tooltip: 'Shift / Day actions',
                        onPressed: _showShiftDrawer,
                        icon: const Icon(Icons.point_of_sale),
                      ),
                      if (_online &&
                          !_localMode &&
                          _pending > 0 &&
                          !phoneLayout)
                        IconButton(
                          tooltip: 'Sync pending sales ($_pending)',
                          onPressed: _syncOnReconnect,
                          icon: Badge(
                            label: Text('$_pending'),
                            child: const Icon(Icons.sync),
                          ),
                        ),
                      IconButton(
                        tooltip: 'Lock screen',
                        onPressed: _lock,
                        icon: const Icon(Icons.lock_outline),
                      ),
                      if (phoneLayout &&
                          ((!_localMode &&
                                  _authorizedRemoteStores.length > 1) ||
                              (_online && !_localMode && _pending > 0)))
                        PopupMenuButton<String>(
                          tooltip: 'More register actions',
                          onSelected: (action) {
                            if (action == 'switch') _switchRemoteStore();
                            if (action == 'sync') _syncOnReconnect();
                          },
                          itemBuilder: (context) => [
                            if (!_localMode &&
                                _authorizedRemoteStores.length > 1)
                              const PopupMenuItem(
                                value: 'switch',
                                child: Text('Switch store'),
                              ),
                            if (_online && !_localMode && _pending > 0)
                              PopupMenuItem(
                                value: 'sync',
                                child: Text('Sync pending sales ($_pending)'),
                              ),
                          ],
                          child: Icon(
                            Icons.more_vert,
                            semanticLabel: _pending > 0
                                ? 'More actions, $_pending pending'
                                : 'More actions',
                          ),
                        ),
                    ],
            ),
            body: Row(
              children: [
                if (usePrimaryRail)
                  _primaryNavigationRail(extended: extendedRail),
                Expanded(
                  child: Stack(
                    children: [
                      Column(
                        children: [
                          if (!showStatusInHeader && !_locked) _statusBar(),
                          if (_error != null && !_locked)
                            MaterialBanner(
                              content: Text(_error!),
                              actions: [
                                TextButton(
                                  onPressed: () =>
                                      setState(() => _error = null),
                                  child: const Text('Dismiss'),
                                ),
                              ],
                            ),
                          Expanded(
                            child: switch (_tab) {
                              0 => _posView(),
                              1 => _historyView(),
                              _ => DashboardScreen(
                                tenant: _tenant,
                                entitlements: _entitlements,
                                subscription: _subscription,
                                storeSettings: _storeSettings,
                                activeStoreUuid: _remoteStoreUuid,
                                businessDay: _day,
                                currentShift: _shift,
                                lowStockCount: _lowStockCount,
                                pendingOfflineSales: _pending,
                                standalone: _localMode,
                                online: _online,
                                lastCloudRefresh: _lastCloudRefresh,
                                onOpenAdminPortal: _canOpenWebAdminPortal
                                    ? () => _openAdminPortal('/reports')
                                    : null,
                              ),
                            },
                          ),
                        ],
                      ),
                      if (_locked) _lockScreen(),
                    ],
                  ),
                ),
              ],
            ),
            bottomNavigationBar: width < 600 && !_locked
                ? _primaryNavigationBar()
                : null,
          ),
        ),
      ),
    );
  }

  NavigationRail _primaryNavigationRail({required bool extended}) =>
      NavigationRail(
        extended: extended,
        labelType: extended ? null : NavigationRailLabelType.all,
        selectedIndex: _tab,
        onDestinationSelected: (index) => setState(() => _tab = index),
        destinations: [
          const NavigationRailDestination(
            icon: Icon(Icons.storefront_outlined),
            label: Text('POS'),
          ),
          NavigationRailDestination(
            icon: _pendingBadge(const Icon(Icons.receipt_long_outlined)),
            label: const Text('Receipts'),
          ),
          const NavigationRailDestination(
            icon: Icon(Icons.dashboard_outlined),
            label: Text('Dashboard'),
          ),
        ],
      );

  Widget _primaryNavigationBar() => SafeArea(
    top: false,
    child: NavigationBar(
      selectedIndex: _tab,
      onDestinationSelected: (index) => setState(() => _tab = index),
      destinations: [
        const NavigationDestination(
          icon: Icon(Icons.storefront_outlined),
          label: 'POS',
        ),
        NavigationDestination(
          icon: _pendingBadge(const Icon(Icons.receipt_long_outlined)),
          label: 'Receipts',
        ),
        const NavigationDestination(
          icon: Icon(Icons.dashboard_outlined),
          label: 'Dashboard',
        ),
      ],
    ),
  );

  Widget _pendingBadge(Widget child) =>
      _pending > 0 ? Badge(label: Text('$_pending'), child: child) : child;

  Widget _statusBar({bool compact = false}) {
    final semantic =
        Theme.of(context).extension<PosSemanticColors>() ??
        PosSemanticColors.locked;
    final daySales = DashboardScreen.netSales(_day);
    final cashierName = '${_shift?['cashier_name'] ?? ''}'.trim();
    final statusItems = <Widget>[
      _statusPill(
        label: _localMode
            ? 'Standalone'
            : _online
            ? 'Online'
            : 'Offline',
        icon: _localMode
            ? Icons.phonelink
            : _online
            ? Icons.cloud_done_outlined
            : Icons.cloud_off_outlined,
        foreground: _localMode
            ? Theme.of(context).colorScheme.primary
            : _online
            ? semantic.positive
            : semantic.warning,
        background: _localMode
            ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.10)
            : _online
            ? AppColors.successSoft
            : AppColors.warningSoft,
        compact: compact,
      ),
      if (_day != null)
        _statusPill(
          label: _shift == null ? 'Business day open' : 'Shift open',
          icon: _shift == null
              ? Icons.event_available_outlined
              : Icons.point_of_sale,
          foreground: AppColors.inkSecondary,
          background: AppColors.surfaceSubtle,
          compact: compact,
        ),
      if (cashierName.isNotEmpty)
        _statusPill(
          label: cashierName,
          icon: Icons.person_outline,
          foreground: AppColors.inkSecondary,
          background: AppColors.surfaceSubtle,
          compact: compact,
        ),
      if (_pending > 0)
        _statusPill(
          label: _localMode ? '$_pending on device' : '$_pending pending',
          icon: Icons.cloud_upload_outlined,
          foreground: semantic.warning,
          background: AppColors.warningSoft,
          compact: compact,
        ),
      _statusPill(
        label: 'Today ${_money(daySales)}',
        icon: Icons.payments_outlined,
        foreground: Theme.of(context).colorScheme.primary,
        background: Theme.of(context).colorScheme.primary
            .withValues(alpha: 0.10),
        compact: compact,
      ),
    ];
    if (compact) {
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (var index = 0; index < statusItems.length; index++) ...[
              if (index > 0) const SizedBox(width: 6),
              statusItems[index],
            ],
          ],
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(bottom: BorderSide(color: AppColors.border)),
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: statusItems,
      ),
    );
  }

  Widget _statusPill({
    required String label,
    required IconData icon,
    required Color foreground,
    required Color background,
    bool compact = false,
  }) => Container(
    padding: EdgeInsets.symmetric(
      horizontal: compact ? 7 : 9,
      vertical: compact ? 4 : 5,
    ),
    decoration: BoxDecoration(
      color: background,
      borderRadius: BorderRadius.circular(20),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: compact ? 12 : 14, color: foreground),
        SizedBox(width: compact ? 4 : 5),
        Text(
          label,
          style: TextStyle(
            color: foreground,
            fontSize: compact ? 11 : 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    ),
  );

  String _money(double amount) => '₱${amount.toStringAsFixed(2)}';

  Widget _lockScreen() {
    final title = _day == null
        ? 'Store Closed'
        : _shift == null
        ? 'No Active Shift'
        : 'Register Locked';
    final action = _day == null
        ? _startDay
        : _shift == null
        ? _startShift
        : _unlock;
    final button = _day == null
        ? 'Start Business Day'
        : _shift == null
        ? 'Start Shift'
        : 'Unlock with PIN';
    return Positioned.fill(
      child: ColoredBox(
        color: AppColors.inkPrimary,
        child: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.lock, size: 62, color: Colors.white),
                  const SizedBox(height: 16),
                  Text(
                    title,
                    style: Theme.of(context).textTheme.headlineMedium
                        ?.copyWith(color: Colors.white),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _day == null
                        ? 'An administrator PIN is required to open today’s counter.'
                        : _shift == null
                        ? 'A cashier PIN and opening float are required.'
                        : 'Enter your staff PIN to continue.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white70),
                  ),
                  if (_day == null)
                    const Padding(
                      padding: EdgeInsets.only(top: 18),
                      child: Text(
                        'Opening counter  ₱0.00',
                        style: TextStyle(color: Colors.white, fontSize: 18),
                      ),
                    ),
                  const SizedBox(height: 24),
                  FilledButton.icon(
                    onPressed: action,
                    icon: Icon(
                      _day == null
                          ? Icons.today
                          : _shift == null
                          ? Icons.play_arrow
                          : Icons.lock_open,
                    ),
                    label: Text(button),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _shortcutParkOrder() {
    if (_tab == 0 && !_locked) _parkCurrentCart();
  }

  void _shortcutCheckout() {
    if (_tab == 0 && !_locked) _checkout();
  }

  void _focusProductSearch() {
    if (_tab != 0 || _locked) return;
    _searchFocusNode.requestFocus();
    _search.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _search.text.length,
    );
  }

  Future<void> _browseCatalog() async {
    if (_tab != 0 || _locked || !context.mounted) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final selected = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialogContext) {
        var query = '';
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final matches = _products.where((product) {
              if (product['is_active'] == false) return false;
              final normalized = query.trim().toLowerCase();
              if (normalized.isEmpty) return true;
              return '${product['name']}'.toLowerCase().contains(normalized) ||
                  '${product['sku'] ?? ''}'.toLowerCase().contains(
                    normalized,
                  ) ||
                  '${product['barcode'] ?? ''}'.toLowerCase().contains(
                    normalized,
                  );
            }).toList();
            return AlertDialog(
              title: const Text('Browse catalog'),
              content: SizedBox(
                width: 520,
                height: 480,
                child: Column(
                  children: [
                    TextField(
                      autofocus: true,
                      decoration: const InputDecoration(
                        hintText: 'Search name, SKU, or barcode',
                        prefixIcon: Icon(Icons.search),
                      ),
                      onChanged: (value) => setDialogState(() => query = value),
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: matches.isEmpty
                          ? const Center(child: Text('No matching products.'))
                          : ListView.builder(
                              itemCount: matches.length,
                              itemBuilder: (context, index) {
                                final product = matches[index];
                                return ListTile(
                                  leading:
                                      _showProductImages &&
                                          product['image_blob'] is Uint8List
                                      ? Image.memory(
                                          product['image_blob'] as Uint8List,
                                          width: 40,
                                          height: 40,
                                          fit: BoxFit.cover,
                                        )
                                      : const Icon(Icons.inventory_2_outlined),
                                  title: Text('${product['name']}'),
                                  subtitle: Text(
                                    '${product['sku'] ?? 'No SKU'} · Stock ${_number(product['stock_qty']).toStringAsFixed(0)}',
                                  ),
                                  trailing: Text(_money(_price(product))),
                                  onTap: () =>
                                      Navigator.pop(dialogContext, product),
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Close'),
                ),
              ],
            );
          },
        );
      },
    );
    if (!context.mounted || selected == null) return;
    await _addProduct(selected);
  }

  Future<void> _setPosViewMode(String value) async {
    final previous = _posViewMode;
    setState(() => _posViewMode = value);
    try {
      await _db.savePosPreferences(viewMode: value);
      if (!context.mounted) return;
      _storeSettings['pos_view_mode'] = value;
      if (value == 'SCAN_FIRST') {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _focusProductSearch();
        });
      }
    } catch (error) {
      if (!context.mounted) return;
      setState(() => _posViewMode = previous);
      _message('POS view mode could not be saved: $error');
    }
  }

  Future<void> _setProductImagesVisible(bool value) async {
    final previous = _showProductImages;
    setState(() => _showProductImages = value);
    try {
      await _db.savePosPreferences(showProductImages: value);
      if (!context.mounted) return;
      _storeSettings['show_product_images'] = value;
    } catch (error) {
      if (!context.mounted) return;
      setState(() => _showProductImages = previous);
      _message('Image visibility preference could not be saved: $error');
    }
  }

  Widget _posView() {
    final query = _search.text.trim().toLowerCase();
    final filtered = _products.where((product) {
      if (product['is_active'] == false) return false;
      final matchesCategory =
          _selectedCategory == null ||
          '${product['category_id']}' == _selectedCategory;
      final matchesQuery =
          query.isEmpty ||
          '${product['name']}'.toLowerCase().contains(query) ||
          '${product['sku'] ?? ''}'.toLowerCase().contains(query) ||
          '${product['barcode'] ?? ''}'.toLowerCase().contains(query);
      return matchesCategory && matchesQuery;
    }).toList();
    final content = LayoutBuilder(
      builder: (context, constraints) {
        final totalWidth = MediaQuery.sizeOf(context).width;
        final wide =
            constraints.maxWidth >= 900 ||
            (totalWidth >= 900 && constraints.maxWidth >= 640);
        if (wide) {
          final scanFirst = _posViewMode == 'SCAN_FIRST';
          final products = _productCatalog(
            filtered,
            showScannedItems: scanFirst,
          );
          return Row(
            children: [
              Expanded(child: products),
              const VerticalDivider(width: 1, thickness: 1),
              SizedBox(
                width: scanFirst ? 360 : 376,
                child: scanFirst ? _classicCheckoutPanel() : _cartPanel(),
              ),
            ],
          );
        }
        final products = _productCatalog(filtered, showScannedItems: false);
        return Column(
          children: [
            Expanded(child: products),
            if (_cart.isNotEmpty || _parkedOrders.isNotEmpty) _cartFooter(),
          ],
        );
      },
    );
    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(
        visualDensity: VisualDensity.compact,
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            minimumSize: const Size(64, 40),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(64, 40),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          ),
        ),
        iconButtonTheme: IconButtonThemeData(
          style: IconButton.styleFrom(
            minimumSize: const Size(40, 40),
            padding: const EdgeInsets.all(8),
          ),
        ),
        inputDecorationTheme: theme.inputDecorationTheme.copyWith(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 10,
          ),
        ),
      ),
      child: content,
    );
  }

  Widget _productCatalog(
    List<Map<String, dynamic>> filtered, {
    required bool showScannedItems,
  }) => Column(
    children: [
      if (_isRestaurant) _restaurantControls(),
      if (_hasLoyalty) _loyaltyControls(),
      if (_pointsLoyaltyEnabled) _pointsControls(),
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compact = constraints.maxWidth < 340;
            return Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _search,
                    focusNode: _searchFocusNode,
                    autofocus: _posViewMode == 'SCAN_FIRST',
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (value) => _addBarcode(value.trim()),
                    decoration: InputDecoration(
                      hintText: _posViewMode == 'SCAN_FIRST'
                          ? 'Scan barcode or enter SKU'
                          : 'Search products',
                      prefixIcon: const Icon(Icons.search),
                    ),
                  ),
                ),
                if (_localMode && !compact) ...[
                  const SizedBox(width: 8),
                  IconButton.filledTonal(
                    tooltip: 'Add product',
                    onPressed: _addLocalProduct,
                    icon: const Icon(Icons.add_box_outlined),
                  ),
                ],
                const SizedBox(width: 8),
                PopupMenuButton<String>(
                  tooltip: 'More POS actions',
                  icon: const Icon(Icons.more_vert),
                  onSelected: (action) {
                    if (action == 'quick_amount') {
                      _addOpenPriceItem();
                    } else if (action == 'browse_catalog') {
                      _browseCatalog();
                    } else if (action == 'toggle_mode') {
                      _setPosViewMode(
                        _posViewMode == 'TOUCH_TILE'
                            ? 'SCAN_FIRST'
                            : 'TOUCH_TILE',
                      );
                    } else if (action == 'toggle_images') {
                      _setProductImagesVisible(!_showProductImages);
                    } else if (action == 'add_product') {
                      _addLocalProduct();
                    }
                  },
                  itemBuilder: (context) => [
                    if (_localMode)
                      const PopupMenuItem(
                        value: 'add_product',
                        child: Text('Add product'),
                      ),
                    const PopupMenuItem(
                      value: 'quick_amount',
                      child: Text('Quick amount'),
                    ),
                    if (_posViewMode == 'SCAN_FIRST')
                      const PopupMenuItem(
                        value: 'browse_catalog',
                        child: Text('Browse catalog · F3'),
                      ),
                    PopupMenuItem(
                      value: 'toggle_mode',
                      child: Text(
                        _posViewMode == 'TOUCH_TILE'
                            ? 'Switch to Scan First'
                            : 'Switch to Touch Tiles',
                      ),
                    ),
                    PopupMenuItem(
                      value: 'toggle_images',
                      child: Text(
                        _showProductImages
                            ? 'Hide product images'
                            : 'Show product images',
                      ),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
      if (_posViewMode == 'TOUCH_TILE') ...[
        SizedBox(
          height: 48,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: ChoiceChip(
                  label: const Text('All'),
                  selected: _selectedCategory == null,
                  onSelected: (_) => setState(() => _selectedCategory = null),
                ),
              ),
              for (final category in _categories) _categoryFilterChip(category),
            ],
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final columns = constraints.maxWidth >= 1000
                  ? 5
                  : constraints.maxWidth >= 700
                  ? 4
                  : constraints.maxWidth >= 440
                  ? 3
                  : 2;
              return GridView.builder(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  crossAxisSpacing: 10,
                  mainAxisSpacing: 10,
                  childAspectRatio: 0.92,
                ),
                itemCount: filtered.length,
                itemBuilder: (context, index) => _productCard(filtered[index]),
              );
            },
          ),
        ),
      ] else if (showScannedItems)
        Expanded(child: _classicCartItemsPanel())
      else
        const Expanded(
          child: Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                'Scan a product barcode or use Browse Catalog to add an item.\nF2 Search · F3 Catalog · F4 Park · F8 Checkout',
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ),
    ],
  );

  Future<void> _addLocalProduct() async {
    final product = await showDialog<_LocalProductDraft>(
      context: context,
      builder: (_) => const _LocalProductDialog(),
    );
    if (!context.mounted || product == null) return;
    try {
      await _db.addLocalProduct(
        name: product.name,
        sellingPrice: product.sellingPrice,
        openingStock: product.openingStock,
        performedBy: {
          'id': _shift?['cashier_id'],
          'name': _shift?['cashier_name'],
        },
      );
      if (!context.mounted) return;
      await _refresh();
    } catch (error) {
      if (!context.mounted) return;
      _message('Product could not be saved locally: $error');
    }
  }

  Widget _restaurantControls() => Padding(
    padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
    child: Row(
      children: [
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'dine_in', label: Text('Dine-In')),
            ButtonSegment(value: 'take_out', label: Text('Take-Out')),
          ],
          selected: {_orderType},
          onSelectionChanged: (value) =>
              setState(() => _orderType = value.first),
        ),
        if (_orderType == 'dine_in') ...[
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              decoration: const InputDecoration(
                labelText: 'Table',
                isDense: true,
              ),
              onChanged: (value) => _tableLabel = value,
            ),
          ),
        ],
      ],
    ),
  );

  Widget _loyaltyControls() => Padding(
    padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
    child: Column(
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _loyaltySearch,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(
                  hintText: 'Find member · 09XX...',
                  prefixIcon: Icon(Icons.card_membership),
                  isDense: true,
                ),
              ),
            ),
            IconButton(
              onPressed: _lookupLoyalty,
              icon: const Icon(Icons.search),
            ),
            IconButton(
              onPressed: _quickAddCustomer,
              icon: const Icon(Icons.person_add_alt_1),
            ),
          ],
        ),
        if (_customer != null)
          Column(
            children: [
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  '${_customer!['name']} · ${_customer!['stamps_balance']} stamps',
                ),
                subtitle: Text(
                  '${_customer!['stamps_balance']} / ${_loyaltyProgram?['stamps_required'] ?? 0} stamps',
                ),
                trailing: TextButton(
                  onPressed: () => _toggleLoyaltyRedeem(!_loyaltyRedeem),
                  child: Text(
                    _loyaltyRedeem ? 'Reward selected' : 'Redeem Reward',
                  ),
                ),
              ),
              LinearProgressIndicator(
                value:
                    (_number(_customer!['stamps_balance']) /
                            (_number(_loyaltyProgram?['stamps_required']) == 0
                                ? 1
                                : _number(_loyaltyProgram?['stamps_required'])))
                        .clamp(0, 1)
                        .toDouble(),
              ),
            ],
          )
        else if (_customerMatches.isNotEmpty)
          SizedBox(
            height: 58,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final customer in _customerMatches)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ActionChip(
                      label: Text(
                        '${customer['name']} · ${customer['stamps_balance']}',
                      ),
                      onPressed: () => setState(() => _customer = customer),
                    ),
                  ),
              ],
            ),
          ),
      ],
    ),
  );

  Widget _pointsControls() => Padding(
    padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
    child: Column(
      children: [
        if (_pointsCustomer == null)
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _pointsSearch,
                  decoration: const InputDecoration(
                    hintText: 'Find points member',
                    prefixIcon: Icon(Icons.stars_outlined),
                    isDense: true,
                  ),
                  onSubmitted: (_) => _lookupPointsCustomer(),
                ),
              ),
              IconButton(
                tooltip: 'Search points members',
                onPressed: _lookupPointsCustomer,
                icon: const Icon(Icons.search),
              ),
              IconButton(
                tooltip: 'Add points member',
                onPressed: _addPointsCustomer,
                icon: const Icon(Icons.person_add_alt_1),
              ),
            ],
          )
        else
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(
              '${_pointsCustomer!['name']} · ${_pointsCustomer!['points_balance']} points',
            ),
            subtitle: const Text('Points are earned from eligible sales.'),
            trailing: Wrap(
              spacing: 4,
              children: [
                TextButton(
                  onPressed: _adjustSelectedPoints,
                  child: const Text('Adjust'),
                ),
                IconButton(
                  tooltip: 'Remove points member',
                  onPressed: () => setState(() {
                    _pointsCustomer = null;
                    _redeemPoints.clear();
                  }),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
        if (_pointsCustomerMatches.isNotEmpty)
          SizedBox(
            height: 54,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final customer in _pointsCustomerMatches)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ActionChip(
                      label: Text(
                        '${customer['name']} · ${customer['points_balance']} pts',
                      ),
                      onPressed: () => setState(() {
                        _pointsCustomer = customer;
                        _pointsCustomerMatches = [];
                        _pointsSearch.clear();
                      }),
                    ),
                  ),
              ],
            ),
          ),
        if (_pointsCustomer != null)
          TextField(
            controller: _redeemPoints,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: 'Redeem points',
              helperText:
                  'Available: ${_pointsCustomer!['points_balance']} · ${_number(_storeSettings['loyalty_redeem_centavos_per_point']) / 100} ₱ per point',
              isDense: true,
            ),
            onChanged: (_) => setState(() {}),
          ),
      ],
    ),
  );

  Color? _categoryColor(Map<String, dynamic>? category) {
    final value = category?['color'];
    if (value is! String) return null;
    final hex = value.trim().replaceFirst('#', '');
    if (!RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(hex)) return null;
    return Color(0xFF000000 | int.parse(hex, radix: 16));
  }

  Color _categoryForeground(Color background) =>
      background.computeLuminance() > 0.179 ? Colors.black : Colors.white;

  Widget _categoryFilterChip(Map<String, dynamic> category) {
    final selected = _selectedCategory == '${category['id']}';
    final color = _categoryColor(category);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3),
      child: ChoiceChip(
        label: Text('${category['name']}'),
        selected: selected,
        selectedColor: color,
        backgroundColor: color?.withValues(alpha: .14),
        labelStyle: TextStyle(
          color: selected && color != null
              ? _categoryForeground(color)
              : AppColors.inkPrimary,
        ),
        onSelected: (_) =>
            setState(() => _selectedCategory = '${category['id']}'),
      ),
    );
  }

  bool _hasExpiringBatchSoon(List batches) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    return batches.whereType<Map>().any((batch) {
      final quantity = batch['qty_after'];
      if (quantity is num && quantity <= 0) return false;
      final expiry = DateTime.tryParse('${batch['expiry_date'] ?? ''}');
      if (expiry == null) return false;
      final expiryDay = DateTime(expiry.year, expiry.month, expiry.day);
      final daysUntilExpiry = expiryDay.difference(today).inDays;
      return daysUntilExpiry >= 0 && daysUntilExpiry <= 30;
    });
  }

  Widget _productCard(Map<String, dynamic> product) {
    final semantic =
        Theme.of(context).extension<PosSemanticColors>() ??
        PosSemanticColors.locked;
    final stock = _number(product['stock_qty']);
    final category = _categories.where(
      (item) => item['id'] == product['category_id'],
    );
    final outOfStock = product['track_inventory'] == true && stock <= 0;
    final lowStock =
        product['track_inventory'] == true &&
        (stock <= _number(product['low_stock_threshold']) ||
            _cartQuantityForProduct(product['id'] as int) > stock);
    final stockColor = outOfStock
        ? semantic.danger
        : lowStock
        ? semantic.warning
        : semantic.positive;
    final batchList = product['active_batches'] is List
        ? product['active_batches'] as List
        : const [];
    final expiringSoon = _hasExpiringBatchSoon(batchList);
    final imageBlob = product['image_blob'];
    final categoryColor = _categoryColor(
      category.isEmpty ? null : category.first,
    );
    final sku = '${product['sku'] ?? ''}'.trim();
    final productName = '${product['name'] ?? ''}'.trim();
    final categoryName = category.isNotEmpty
        ? '${category.first['name']}'.trim()
        : '';
    final fallbackLabel = productName.isNotEmpty
        ? productName.substring(0, 1).toUpperCase()
        : categoryName.isNotEmpty
        ? categoryName.substring(0, 1).toUpperCase()
        : '•';
    return Card(
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: categoryColor == null
            ? BorderSide.none
            : BorderSide(color: categoryColor, width: 1.5),
      ),
      child: InkWell(
        onTap: () => _addProduct(product),
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Stack(
                  children: [
                    _showProductImages && imageBlob is Uint8List
                        ? Container(
                            height: 78,
                            width: double.infinity,
                            color: AppColors.surfaceSubtle,
                            alignment: Alignment.center,
                            child: Image.memory(
                              imageBlob,
                              width: double.infinity,
                              height: 78,
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) => const Icon(
                                Icons.inventory_2_outlined,
                                size: 34,
                                color: AppColors.inkMuted,
                              ),
                            ),
                          )
                        : Container(
                            height: 78,
                            width: double.infinity,
                            color: AppColors.surfaceSubtle,
                            alignment: Alignment.center,
                            child: Text(
                              fallbackLabel,
                              style: const TextStyle(
                                color: AppColors.inkMuted,
                                fontSize: 36,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                    if (expiringSoon)
                      Positioned(
                        top: 4,
                        right: 4,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.warningSoft,
                            border: Border.all(color: AppColors.warning),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Text(
                            'Expiring soon',
                            style: TextStyle(
                              color: AppColors.warning,
                              fontSize: 9,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '${product['name']}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AppColors.inkPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (sku.isNotEmpty || categoryName.isNotEmpty) ...[
                const SizedBox(height: 2),
                Row(
                  children: [
                    if (sku.isNotEmpty)
                      Expanded(
                        child: Text(
                          sku,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: AppColors.inkSecondary,
                            fontSize: 10,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    if (sku.isNotEmpty && categoryName.isNotEmpty)
                      const SizedBox(width: 4),
                    if (categoryName.isNotEmpty)
                      Flexible(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: categoryColor ?? AppColors.surfaceSubtle,
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            categoryName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: categoryColor == null
                                  ? AppColors.inkSecondary
                                  : _categoryForeground(categoryColor),
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 3),
              Text(
                _money(_price(product)),
                style: AppTextStyles.price.copyWith(
                  color: Theme.of(context).colorScheme.primary,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 3),
              if (product['track_inventory'] == true ||
                  (_moduleEnabled('retail') &&
                      product['wholesale_price'] != null))
                Row(
                  children: [
                    if (product['track_inventory'] == true)
                      Flexible(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: outOfStock
                                ? AppColors.dangerSoft
                                : lowStock
                                ? AppColors.warningSoft
                                : AppColors.successSoft,
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            outOfStock
                                ? 'Out of stock'
                                : _isPharmacy && batchList.isNotEmpty
                                ? 'Batch ${batchList.first['batch_number'] ?? ''} · ${batchList.first['expiry_date'] ?? ''}'
                                : 'Stock ${stock.toStringAsFixed(product['allows_decimal_quantity'] == true ? 2 : 0)} ${product['unit_name'] ?? ''}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTextStyles.quantity.copyWith(
                              color: stockColor,
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                    if (_moduleEnabled('retail') &&
                        product['wholesale_price'] != null)
                      const Padding(
                        padding: EdgeInsets.only(left: 4),
                        child: Icon(
                          Icons.local_offer_outlined,
                          size: 16,
                          color: AppColors.inkMuted,
                          semanticLabel: 'Wholesale available',
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  ({double subtotal, double discount, double total, SaleTaxBreakdown tax})
  _cartAmounts() {
    final cartLines = _cart.values.toList();
    final grossAmounts = [
      for (final line in cartLines) _lineGrossCentavos(line),
    ];
    final lineDiscounts = [
      for (var index = 0; index < cartLines.length; index++)
        _lineDiscountCentavos(cartLines[index], grossAmounts[index]),
    ];
    final afterLineDiscount = [
      for (var index = 0; index < cartLines.length; index++)
        grossAmounts[index] - lineDiscounts[index],
    ];
    final cartDiscountBase = afterLineDiscount.fold<int>(
      0,
      (sum, amount) => sum + amount,
    );
    final cartDiscount = _loyaltyRedeem
        ? (accounting.centsFromPesos(_rewardDiscount()))
              .clamp(0, cartDiscountBase)
              .toInt()
        : _cartDiscount == null
        ? 0
        : _discountCentavos(cartDiscountBase, _cartDiscount!);
    final allocations = cartDiscount == 0
        ? const <int, int>{}
        : accounting.allocateDiscountLargestRemainder(
            discountCents: cartDiscount,
            lines: [
              for (var index = 0; index < cartLines.length; index++)
                accounting.DiscountLine(
                  lineIndex: index,
                  amountCents: afterLineDiscount[index],
                ),
            ],
          );
    final taxLines = <ReceiptTaxLine>[];
    for (var index = 0; index < cartLines.length; index++) {
      final line = cartLines[index];
      final category = line.product['tax_category'];
      final validCategory =
          category == 'standard' ||
          category == 'exempt' ||
          category == 'zero_rated';
      taxLines.add(
        ReceiptTaxLine(
          lineIndex: index,
          grossCentavos: grossAmounts[index],
          taxCategory: validCategory ? category as String : 'standard',
          scPwdEligible: line.scPwdEligible,
          lineDiscountCentavos: lineDiscounts[index],
          allocatedCartDiscountCentavos: allocations[index] ?? 0,
        ),
      );
    }
    final tax = calculateReceiptTaxBreakdown(
      lines: taxLines,
      regime: _taxRegime,
      vatRate: _vatRate,
      seniorPwd: _seniorPwd,
    );
    return (
      subtotal: tax.subtotal,
      discount: tax.discountAmount,
      total: tax.grandTotal,
      tax: tax,
    );
  }

  int _lineGrossCentavos(_CartLine line) =>
      (_linePrice(line) * line.quantity * 100).round();

  int _lineDiscountCentavos(_CartLine line, int grossCentavos) =>
      line.discount == null
      ? 0
      : _discountCentavos(grossCentavos, line.discount!);

  int _discountCentavos(int baseCentavos, _DiscountSpec spec) {
    final amount = spec.kind == _DiscountKind.percentage
        ? (baseCentavos * spec.value / 100).round()
        : accounting.centsFromPesos(spec.value);
    return amount.clamp(0, baseCentavos).toInt();
  }

  String? _activeDiscountReason() {
    final reasons = <String>{
      if (_seniorPwd) 'Senior/PWD · ${_scPwdName ?? ''} (${_scPwdId ?? ''})',
      if (_cartDiscount != null) _cartDiscount!.reason,
      if (_loyaltyRedeem) 'Loyalty reward',
      for (final line in _cart.values)
        if (line.discount != null) line.discount!.reason,
    }.where((reason) => reason.trim().isNotEmpty);
    final reason = reasons.join('; ');
    return reason.isEmpty ? null : reason;
  }

  Widget _taxBreakdownRows(SaleTaxBreakdown tax) {
    if (tax.taxRegime == accounting.TaxRegime.percentageTax) {
      return const Align(
        alignment: Alignment.centerLeft,
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: 4),
          child: Text(
            'PERCENTAGE TAX · business-level regime; no receipt tax added',
            style: TextStyle(
              color: AppColors.inkSecondary,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      );
    }
    if (!tax.isVatRegistered) {
      return const Align(
        alignment: Alignment.centerLeft,
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: 4),
          child: Text(
            'NON-VAT',
            style: TextStyle(
              color: AppColors.inkSecondary,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      );
    }
    return Column(
      children: [
        _totalRow('VATable Sales', tax.taxableSalesTotal),
        _totalRow('VAT Amount', tax.vatAmount),
        _totalRow('VAT-Exempt Sales', tax.vatExemptSalesTotal),
        _totalRow('Zero-Rated Sales', tax.zeroRatedSalesTotal),
        _totalRow('Senior/PWD Discount', -tax.seniorPwdDiscountAmount),
      ],
    );
  }

  Widget _cartDiscountControls({VoidCallback? onChanged}) => Row(
    children: [
      OutlinedButton.icon(
        onPressed: _cart.isEmpty
            ? null
            : () => _applyCartDiscount(onChanged: onChanged),
        icon: const Icon(Icons.discount_outlined),
        label: Text(_cartDiscount == null ? 'Cart discount' : 'Edit discount'),
      ),
      if (_cartDiscount != null) ...[
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            _cartDiscount!.kind == _DiscountKind.percentage
                ? '${_cartDiscount!.value.toStringAsFixed(2)}% · ${_cartDiscount!.reason}'
                : '₱${_cartDiscount!.value.toStringAsFixed(2)} · ${_cartDiscount!.reason}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: AppColors.inkSecondary),
          ),
        ),
        IconButton(
          tooltip: 'Remove cart discount',
          onPressed: () => _removeCartDiscount(onChanged: onChanged),
          icon: const Icon(Icons.close),
        ),
      ],
    ],
  );

  Widget _cartPanel() {
    final amounts = _cartAmounts();
    return DecoratedBox(
      decoration: const BoxDecoration(color: AppColors.surface),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 16, 16, 12),
            child: Row(
              children: [
                const Icon(Icons.shopping_bag_outlined, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Current sale',
                    overflow: TextOverflow.ellipsis,
                    maxLines: 1,
                    style: Theme.of(context).textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${_cart.length} ${_cart.length == 1 ? 'item' : 'items'}',
                  maxLines: 1,
                  style: const TextStyle(color: AppColors.inkSecondary),
                ),
                IconButton(
                  tooltip: 'Parked Orders (${_parkedOrders.length})',
                  onPressed: _showParkedOrders,
                  icon: Badge.count(
                    count: _parkedOrders.length,
                    isLabelVisible: _parkedOrders.isNotEmpty,
                    child: const Icon(Icons.pending_actions_outlined),
                  ),
                ),
                if (_cart.isNotEmpty)
                  IconButton(
                    tooltip: 'Clear cart',
                    onPressed: _clearCart,
                    icon: const Icon(Icons.delete_sweep_outlined),
                  ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _cart.isEmpty
                ? const Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.shopping_cart_outlined,
                          size: 36,
                          color: AppColors.inkMuted,
                        ),
                        SizedBox(height: 8),
                        Text(
                          'Add products to start a sale',
                          style: TextStyle(color: AppColors.inkSecondary),
                        ),
                      ],
                    ),
                  )
                : ListView(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    children: [
                      for (final entry in _cart.entries)
                        _cartLineTile(entry.key, entry.value),
                    ],
                  ),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            decoration: const BoxDecoration(
              color: AppColors.canvas,
              border: Border(top: BorderSide(color: AppColors.border)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_moduleEnabled('retail') || _isPharmacy)
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Senior/PWD · 20% VAT-exempt'),
                    value: _seniorPwd,
                    onChanged: _cart.isEmpty
                        ? null
                        : (value) => _toggleSeniorPwd(value ?? false),
                  ),
                _cartDiscountControls(),
                _totalRow('Subtotal', amounts.subtotal),
                if (amounts.discount > 0)
                  _totalRow('Discount', -amounts.discount),
                _taxBreakdownRows(amounts.tax),
                const Divider(height: 18),
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Total',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    Text(_money(amounts.total), style: AppTextStyles.total),
                  ],
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: FilledButton.icon(
                    onPressed: _cart.isEmpty ? null : _checkout,
                    icon: const Icon(Icons.payment),
                    label: Text(
                      _cart.isEmpty
                          ? 'Charge'
                          : 'Charge ${_money(amounts.total)}',
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _classicCartItemsPanel() => DecoratedBox(
    decoration: const BoxDecoration(color: AppColors.surface),
    child: Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 14, 12),
          child: Row(
            children: [
              const Icon(Icons.receipt_long_outlined, size: 22),
              const SizedBox(width: 10),
              Text(
                'Scanned items',
                style: Theme.of(context).textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(width: 12),
              Text(
                '${_cart.length} ${_cart.length == 1 ? 'item' : 'items'}',
                style: const TextStyle(color: AppColors.inkSecondary),
              ),
              const Spacer(),
              if (_cart.isNotEmpty)
                IconButton(
                  tooltip: 'Clear cart',
                  onPressed: _clearCart,
                  icon: const Icon(Icons.delete_sweep_outlined),
                ),
            ],
          ),
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.fromLTRB(22, 10, 20, 8),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  'ITEM / QUANTITY',
                  style: TextStyle(
                    color: AppColors.inkSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Text(
                'AMOUNT',
                style: TextStyle(
                  color: AppColors.inkSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: _cart.isEmpty
              ? const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.qr_code_scanner,
                        size: 42,
                        color: AppColors.inkMuted,
                      ),
                      SizedBox(height: 10),
                      Text(
                        'Scanned items will appear here',
                        style: TextStyle(color: AppColors.inkSecondary),
                      ),
                    ],
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  children: [
                    for (final entry in _cart.entries)
                      _cartLineTile(entry.key, entry.value, compact: true),
                  ],
                ),
        ),
      ],
    ),
  );

  Widget _classicCheckoutPanel() {
    final amounts = _cartAmounts();
    return DecoratedBox(
      decoration: const BoxDecoration(color: AppColors.surface),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 12, 8),
            child: Row(
              children: [
                const Icon(Icons.point_of_sale_outlined, size: 21),
                const SizedBox(width: 9),
                Text(
                  'Cashout',
                  style: Theme.of(context).textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_moduleEnabled('retail') || _isPharmacy)
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Senior/PWD · 20% VAT-exempt'),
                      value: _seniorPwd,
                      onChanged: _cart.isEmpty
                          ? null
                          : (value) => _toggleSeniorPwd(value ?? false),
                    ),
                  _cartDiscountControls(),
                  const SizedBox(height: 8),
                  _totalRow('Subtotal', amounts.subtotal),
                  if (amounts.discount > 0)
                    _totalRow('Discount', -amounts.discount),
                  _taxBreakdownRows(amounts.tax),
                ],
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
            decoration: const BoxDecoration(
              color: AppColors.canvas,
              border: Border(top: BorderSide(color: AppColors.border)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Amount due',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    Text(_money(amounts.total), style: AppTextStyles.total),
                  ],
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  height: 46,
                  child: FilledButton.icon(
                    onPressed: _cart.isEmpty ? null : _checkout,
                    icon: const Icon(Icons.payment),
                    label: Text(
                      _cart.isEmpty
                          ? 'Charge'
                          : 'Charge ${_money(amounts.total)}',
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _totalRow(String label, double amount) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: const TextStyle(color: AppColors.inkSecondary),
          ),
        ),
        Text(_money(amount), style: AppTextStyles.price),
      ],
    ),
  );

  Future<void> _showMobileCart() async {
    final continueToPayment = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final amounts = _cartAmounts();
          return SafeArea(
            top: false,
            minimum: const EdgeInsets.only(bottom: 12),
            child: SizedBox(
              height: MediaQuery.sizeOf(sheetContext).height * .78,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Current sale',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(sheetContext).textTheme.titleLarge
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                        if (_cart.isNotEmpty)
                          IconButton(
                            tooltip: 'Clear cart',
                            onPressed: () => _clearCart(
                              onChanged: () => setSheetState(() {}),
                            ),
                            icon: const Icon(Icons.delete_sweep_outlined),
                          ),
                        Text('${_cart.length} items'),
                      ],
                    ),
                    const Divider(),
                    Expanded(
                      child: ListView(
                        children: [
                          for (final entry in _cart.entries)
                            _cartLineTile(
                              entry.key,
                              entry.value,
                              onChanged: () => setSheetState(() {}),
                            ),
                        ],
                      ),
                    ),
                    if (_moduleEnabled('retail') || _isPharmacy)
                      CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Senior/PWD · 20% VAT-exempt'),
                        value: _seniorPwd,
                        onChanged: (value) => _toggleSeniorPwd(
                          value ?? false,
                          onChanged: () => setSheetState(() {}),
                        ),
                      ),
                    _cartDiscountControls(
                      onChanged: () => setSheetState(() {}),
                    ),
                    _totalRow('Subtotal', amounts.subtotal),
                    if (amounts.discount > 0)
                      _totalRow('Discount', -amounts.discount),
                    _taxBreakdownRows(amounts.tax),
                    const Divider(height: 18),
                    Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'Total',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                        Text(_money(amounts.total), style: AppTextStyles.total),
                      ],
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      height: 52,
                      child: FilledButton(
                        onPressed: _cart.isEmpty
                            ? null
                            : () => Navigator.pop(sheetContext, true),
                        child: const Text('Continue to payment'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
    if (!mounted || !context.mounted || continueToPayment != true) return;
    await _checkout();
  }

  Widget _cartFooter() {
    final amounts = _cartAmounts();
    return DecoratedBox(
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(top: BorderSide(color: AppColors.border)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${_cart.length} ${_cart.length == 1 ? 'item' : 'items'} in cart',
                    style: const TextStyle(color: AppColors.inkSecondary),
                  ),
                  Text(_money(amounts.total), style: AppTextStyles.total),
                ],
              ),
            ),
            const SizedBox(width: 12),
            IconButton(
              tooltip: 'Park current order',
              onPressed: _cart.isEmpty ? null : _parkCurrentCart,
              icon: const Icon(Icons.pause_circle_outline),
            ),
            IconButton(
              tooltip: 'Parked Orders (${_parkedOrders.length})',
              onPressed: _showParkedOrders,
              icon: Badge.count(
                count: _parkedOrders.length,
                isLabelVisible: _parkedOrders.isNotEmpty,
                child: const Icon(Icons.pending_actions_outlined),
              ),
            ),
            SizedBox(
              height: 52,
              child: FilledButton.icon(
                onPressed: _cart.isEmpty ? null : _showMobileCart,
                icon: const Icon(Icons.shopping_cart_checkout),
                label: const Text('View cart'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _cartLineTile(
    String key,
    _CartLine line, {
    VoidCallback? onChanged,
    bool compact = false,
  }) {
    final modifiers = line.product['modifiers'] is List
        ? line.product['modifiers'] as List
        : const [];
    return Container(
      padding: EdgeInsets.symmetric(vertical: compact ? 5 : 9),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: AppColors.border)),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${line.product['name']}${line.variant == null ? '' : ' · ${line.variant?['name'] ?? ''}'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.inkPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (!line.isOpenPrice &&
                  (_number(line.product['stock_qty']) <= 0 ||
                      (line.product['id'] is int &&
                          _cartQuantityForProduct(line.product['id'] as int) >
                              _number(line.product['stock_qty']))))
                Container(
                  margin: const EdgeInsets.only(left: 6),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.warningSoft,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Text(
                    'Low stock',
                    style: TextStyle(color: AppColors.warning, fontSize: 10),
                  ),
                ),
              const SizedBox(width: 8),
              Text(
                _money(_linePrice(line) * line.quantity),
                style: AppTextStyles.price,
              ),
            ],
          ),
          if (line.itemNote != null)
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text(
                  'Note: ${line.itemNote}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.inkSecondary,
                    fontSize: 11,
                  ),
                ),
              ),
            ),
          if (line.discount != null)
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Discount: ${line.discount!.kind == _DiscountKind.percentage ? '${line.discount!.value.toStringAsFixed(2)}%' : '₱${line.discount!.value.toStringAsFixed(2)}'} · ${line.discount!.reason}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: AppColors.inkSecondary),
                  ),
                ),
                TextButton(
                  onPressed: () =>
                      _removeLineDiscount(line, onChanged: onChanged),
                  child: const Text('Remove'),
                ),
              ],
            ),
          if (_seniorPwd)
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('SC/PWD eligible item'),
              value: line.scPwdEligible,
              onChanged: (value) {
                setState(() => line.scPwdEligible = value ?? false);
                onChanged?.call();
              },
            ),
          Row(
            children: [
              IconButton(
                tooltip: 'Decrease quantity',
                visualDensity: VisualDensity.compact,
                onPressed: () => _decreaseCartLine(key, onChanged),
                icon: const Icon(Icons.remove_circle_outline),
              ),
              Text(
                '${line.quantity} ${line.product['unit_name'] ?? ''}',
                style: AppTextStyles.quantity,
              ),
              IconButton(
                tooltip: 'Increase quantity',
                visualDensity: VisualDensity.compact,
                onPressed: () => _increaseCartLine(key, onChanged),
                icon: const Icon(Icons.add_circle_outline),
              ),
              const Spacer(),
              if (modifiers.isNotEmpty)
                IconButton(
                  tooltip: 'Edit modifiers',
                  icon: const Icon(Icons.tune),
                  onPressed: () =>
                      _editCartLineModifiers(line, onChanged: onChanged),
                ),
              if (_isService && _staff.isNotEmpty)
                Flexible(
                  child: DropdownButton<int>(
                    isExpanded: true,
                    hint: const Text('Staff'),
                    value: line.assignedStaffId,
                    items: _staff
                        .map(
                          (member) => DropdownMenuItem<int>(
                            value: member['id'] as int,
                            child: Text(
                              '${member['name']}',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (value) {
                      setState(() => line.assignedStaffId = value);
                      onChanged?.call();
                    },
                  ),
                ),
            ],
          ),
          Align(
            alignment: Alignment.centerRight,
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: 4,
              children: [
                TextButton.icon(
                  onPressed: () =>
                      _editCartLineNote(line, onChanged: onChanged),
                  icon: const Icon(Icons.sticky_note_2_outlined, size: 16),
                  label: Text(
                    line.itemNote == null ? 'Item note' : 'Edit note',
                  ),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(48, 34),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                ),
                TextButton.icon(
                  onPressed: () =>
                      _editLineDiscount(line, onChanged: onChanged),
                  icon: const Icon(Icons.percent, size: 16),
                  label: Text(line.discount == null ? 'Line discount' : 'Edit'),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(48, 34),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _historyView() {
    if (_receipts.isEmpty) {
      return const Center(
        child: Text('Completed and offline-queued sales will appear here.'),
      );
    }
    return ListView.builder(
      itemCount: _receipts.length,
      itemBuilder: (context, index) {
        final receipt = _receipts[index];
        final sale = receipt['sale'] is Map
            ? Map<String, dynamic>.from(receipt['sale'] as Map)
            : receipt;
        final total = _number(sale['grand_total']);
        final order = receipt['daily_order_no'];
        final orderLabel = order is num
            ? order.toInt().toString().padLeft(3, '0')
            : 'Pending';
        return Card(
          margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          child: ListTile(
            leading: const Icon(Icons.receipt_long),
            title: Text(
              'Order #$orderLabel · ${_money(total)}',
              style: AppTextStyles.price,
            ),
            subtitle: Text(
              '${receipt['receipt_no'] ?? sale['order_number'] ?? 'Offline'} · ${sale['sold_at'] ?? ''}',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.push<void>(
              context,
              MaterialPageRoute(
                builder: (_) => ReceiptScreen(
                  receipt: receipt,
                  settings: {
                    ..._settings,
                    'store_logo_blob': _storeSettings['store_logo_blob'],
                  },
                  database: _db,
                  storeSettings: _storeSettings,
                  printerSettings: _storeSettings,
                  printController: ref.read(posPrintControllerProvider),
                  cloudMode: !_localMode,
                  onlineActionsAvailable: () => canRunOnlineAction(
                    online: _online,
                    localMode: _localMode,
                  ),
                  onVoidSale: _voidSale,
                  onRefundSale: _refundSale,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _LocalProductDraft {
  const _LocalProductDraft({
    required this.name,
    required this.sellingPrice,
    required this.openingStock,
  });

  final String name;
  final double sellingPrice;
  final double openingStock;
}

class _LocalProductDialog extends StatefulWidget {
  const _LocalProductDialog();

  @override
  State<_LocalProductDialog> createState() => _LocalProductDialogState();
}

class _LocalProductDialogState extends State<_LocalProductDialog> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _price = TextEditingController();
  final _stock = TextEditingController(text: '0');

  @override
  void dispose() {
    _name.dispose();
    _price.dispose();
    _stock.dispose();
    super.dispose();
  }

  String? _validateAmount(String? value, String error) {
    final amount = double.tryParse(value ?? '');
    return amount != null && amount.isFinite && amount >= 0 ? null : error;
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    Navigator.pop(
      context,
      _LocalProductDraft(
        name: _name.text.trim(),
        sellingPrice: double.parse(_price.text),
        openingStock: double.parse(_stock.text),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Add product'),
    content: Form(
      key: _formKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextFormField(
            controller: _name,
            autofocus: true,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Product name'),
            validator: (value) => value == null || value.trim().isEmpty
                ? 'Product name is required.'
                : null,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _price,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Selling price',
              prefixText: '₱ ',
            ),
            validator: (value) =>
                _validateAmount(value, 'Enter a valid price.'),
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _stock,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Opening stock'),
            validator: (value) =>
                _validateAmount(value, 'Enter a valid quantity.'),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _submit, child: const Text('Add product')),
    ],
  );
}

class _CartLine {
  _CartLine(this.product, this.variant, {String? uuid, bool? isOpenPrice})
    : uuid = uuid ?? const Uuid().v4(),
      isOpenPrice = isOpenPrice ?? product['is_open_price'] == true,
      scPwdEligible = product['sc_pwd_eligible'] == true,
      batchNumber = _firstBatch(product)?['batch_number'] as String?,
      expiryDate = _firstBatch(product)?['expiry_date'] as String?;

  final Map<String, dynamic> product;
  final Map<String, dynamic>? variant;
  final String uuid;
  final bool isOpenPrice;
  bool scPwdEligible = false;
  _DiscountSpec? discount;
  double quantity = 0;
  final List<Map<String, dynamic>> modifiers = [];
  int? assignedStaffId;
  String? batchNumber;
  String? expiryDate;
  String? itemNote;

  static Map<String, dynamic>? _firstBatch(Map<String, dynamic> product) {
    final batches = product['active_batches'];
    if (batches is List && batches.isNotEmpty && batches.first is Map) {
      return Map<String, dynamic>.from(batches.first as Map);
    }
    return null;
  }
}

enum _DiscountKind { percentage, fixed }

class _DiscountSpec {
  const _DiscountSpec({
    required this.kind,
    required this.value,
    required this.reason,
  });

  final _DiscountKind kind;
  final double value;
  final String reason;
}

class _ScPwdIdentity {
  const _ScPwdIdentity({required this.id, required this.name});

  final String id;
  final String name;
}

class _PaymentLegDraft {
  const _PaymentLegDraft({
    required this.id,
    required this.method,
    required this.tenderedCentavos,
    required this.reference,
  });

  final String id;
  final accounting.TenderMethod method;
  final int tenderedCentavos;
  final String? reference;
}

class _PaymentResult {
  const _PaymentResult(this.legs);

  final List<_PaymentLegDraft> legs;
}

enum _ShiftDrawerAction {
  xReading,
  pettyCashIn,
  pettyCashOut,
  endShift,
  endDay,
  startShift,
  startDay,
}

class _CheckoutSheet extends StatefulWidget {
  const _CheckoutSheet({
    required this.total,
    required this.tax,
    this.loyaltyCreditCentavos = 0,
    this.bankTransferEnabled = false,
    this.gcashQr,
    this.mayaQr,
  });

  final double total;
  final SaleTaxBreakdown tax;
  final int loyaltyCreditCentavos;
  final bool bankTransferEnabled;
  final Uint8List? gcashQr;
  final Uint8List? mayaQr;

  @override
  State<_CheckoutSheet> createState() => _CheckoutSheetState();
}

class _CheckoutSheetState extends State<_CheckoutSheet> {
  final _tender = TextEditingController();
  final _reference = TextEditingController();
  accounting.TenderMethod _method = accounting.TenderMethod.cash;
  bool _verifiedCurrentEwallet = false;
  final List<_PaymentLegDraft> _legs = [];

  @override
  void initState() {
    super.initState();
    if (widget.loyaltyCreditCentavos > 0) {
      _legs.add(
        _PaymentLegDraft(
          id: const Uuid().v4(),
          method: accounting.TenderMethod.loyaltyPoints,
          tenderedCentavos: widget.loyaltyCreditCentavos,
          reference: 'Loyalty points',
        ),
      );
    }
  }

  @override
  void dispose() {
    _tender.dispose();
    _reference.dispose();
    super.dispose();
  }

  int get _totalCentavos => accounting.centsFromPesos(widget.total);

  int get _remainingCentavos {
    var remaining = _totalCentavos;
    for (final leg in _legs) {
      if (remaining <= 0) break;
      remaining -= leg.tenderedCentavos.clamp(0, remaining).toInt();
    }
    return remaining;
  }

  String _money(double amount) => '₱${amount.toStringAsFixed(2)}';

  int get _currentTenderCentavos {
    final amount = double.tryParse(_tender.text);
    return amount == null || !amount.isFinite || amount <= 0
        ? 0
        : accounting.centsFromPesos(amount);
  }

  void _setExactAmount() {
    final remaining = _remainingCentavos;
    if (remaining <= 0) return;
    setState(
      () => _tender.text = accounting
          .pesosFromCents(remaining)
          .toStringAsFixed(2),
    );
  }

  void _addCurrentPayment() {
    if (_isEwallet && !_verifiedCurrentEwallet) return;
    final remaining = _remainingCentavos;
    if (remaining <= 0) {
      _finish();
      return;
    }
    final tendered = _currentTenderCentavos;
    if (tendered <= 0) return;
    if (_method != accounting.TenderMethod.cash && tendered > remaining) {
      return;
    }
    final reference = _reference.text.trim();
    setState(() {
      _legs.add(
        _PaymentLegDraft(
          id: const Uuid().v4(),
          method: _method,
          tenderedCentavos: tendered,
          reference: reference.isEmpty ? null : reference,
        ),
      );
      _tender.clear();
      _reference.clear();
    });
  }

  void _finish({_PaymentLegDraft? current}) {
    if (current != null &&
        (current.method == accounting.TenderMethod.gcash ||
            current.method == accounting.TenderMethod.maya) &&
        !_verifiedCurrentEwallet) {
      return;
    }
    final legs = [..._legs, ?current];
    if (legs.isEmpty) return;
    try {
      accounting.allocatePayments(
        saleId: 'checkout-preview',
        totalCents: _totalCentavos,
        payments: [
          for (final leg in legs)
            accounting.PaymentInput(
              id: leg.id,
              method: leg.method,
              tenderedCents: leg.tenderedCentavos,
            ),
        ],
      );
      Navigator.pop(context, _PaymentResult(legs));
    } on ArgumentError {
      return;
    }
  }

  bool get _isEwallet =>
      _method == accounting.TenderMethod.gcash ||
      _method == accounting.TenderMethod.maya;

  Uint8List? get _currentQr => switch (_method) {
    accounting.TenderMethod.gcash => widget.gcashQr,
    accounting.TenderMethod.maya => widget.mayaQr,
    _ => null,
  };

  Future<void> _showStoreQr() async {
    final qr = _currentQr;
    if (qr == null) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('${_method.name.toUpperCase()} store QR'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Image.memory(qr, width: 260, height: 260, fit: BoxFit.contain),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.warningSoft,
                border: Border.all(color: AppColors.warning),
                borderRadius: BorderRadius.circular(AppRadius.control),
              ),
              child: const Text(
                'DISPLAY ONLY — Verify payment received in your GCash/Maya app before confirming.',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final remaining = _remainingCentavos;
    final tendered = _currentTenderCentavos;
    final paymentOptions = <(accounting.TenderMethod, String)>[
      (accounting.TenderMethod.cash, 'Cash'),
      (accounting.TenderMethod.gcash, 'GCash'),
      (accounting.TenderMethod.maya, 'Maya'),
      if (widget.bankTransferEnabled)
        (accounting.TenderMethod.bank, 'Bank Transfer'),
    ];
    final completesWithCurrent = remaining == 0 || tendered >= remaining;
    final overpaidNonCash =
        _method != accounting.TenderMethod.cash && tendered > remaining;
    final changeCentavos =
        _method == accounting.TenderMethod.cash && tendered > remaining
        ? tendered - remaining
        : 0;
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          10,
          20,
          12 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: SingleChildScrollView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Checkout · ${_money(widget.total)}',
                    style: AppTextStyles.total.copyWith(fontSize: 20),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Remaining due  ${_money(accounting.pesosFromCents(remaining))}',
                    style: AppTextStyles.price,
                  ),
                  if (widget.tax.taxRegime ==
                      accounting.TaxRegime.percentageTax)
                    const Padding(
                      padding: EdgeInsets.only(top: 6),
                      child: Text(
                        'Percentage Tax is a business filing regime; no line tax is added to this receipt.',
                        style: TextStyle(color: AppColors.inkSecondary),
                      ),
                    ),
                  if (!widget.tax.isVatRegistered)
                    const Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'No VAT charged on receipt',
                        style: TextStyle(
                          color: AppColors.inkSecondary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    )
                  else
                    for (final entry in {
                      'VATable Sales': widget.tax.taxableSalesTotal,
                      'VAT Amount': widget.tax.vatAmount,
                      'VAT-Exempt Sales': widget.tax.vatExemptSalesTotal,
                      'Zero-Rated Sales': widget.tax.zeroRatedSalesTotal,
                      'Senior/PWD Discount':
                          -widget.tax.seniorPwdDiscountAmount,
                    }.entries)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                entry.key,
                                style: const TextStyle(
                                  color: AppColors.inkSecondary,
                                ),
                              ),
                            ),
                            Text(
                              '₱${entry.value.toStringAsFixed(2)}',
                              style: AppTextStyles.quantity,
                            ),
                          ],
                        ),
                      ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      for (final (method, label) in paymentOptions)
                        ChoiceChip(
                          label: Text(label),
                          selected: _method == method,
                          onSelected: (_) => setState(() {
                            _method = method;
                            _verifiedCurrentEwallet = false;
                          }),
                        ),
                    ],
                  ),
                  if (_isEwallet) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.warningSoft,
                        border: Border.all(color: AppColors.warning),
                        borderRadius: BorderRadius.circular(AppRadius.control),
                      ),
                      child: const Text(
                        'DISPLAY ONLY — Verify payment received in your GCash/Maya app before confirming.',
                        style: TextStyle(
                          color: AppColors.inkPrimary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (_currentQr != null)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          onPressed: _showStoreQr,
                          icon: const Icon(Icons.qr_code_2),
                          label: const Text('Show Store QR'),
                        ),
                      ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: _verifiedCurrentEwallet,
                      title: const Text('I verified payment was received'),
                      onChanged: (value) => setState(
                        () => _verifiedCurrentEwallet = value ?? false,
                      ),
                    ),
                  ],
                  if (_legs.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    for (final leg in _legs)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          '${switch (leg.method) {
                            accounting.TenderMethod.loyaltyPoints => 'LOYALTY POINTS',
                            accounting.TenderMethod.bank => 'BANK TRANSFER',
                            _ => leg.method.name.toUpperCase(),
                          }} · ${_money(accounting.pesosFromCents(leg.tenderedCentavos))}',
                        ),
                      ),
                  ],
                  if (remaining > 0) ...[
                    const SizedBox(height: 12),
                    TextField(
                      controller: _tender,
                      style: AppTextStyles.price,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        prefixText: '₱ ',
                        labelText: 'Tender amount',
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        ActionChip(
                          avatar: const Icon(Icons.done, size: 16),
                          label: Text(
                            'Exact ${_money(accounting.pesosFromCents(remaining))}',
                          ),
                          onPressed: _setExactAmount,
                        ),
                        if (_method == accounting.TenderMethod.cash)
                          for (final bill in [20, 50, 100, 500, 1000])
                            ActionChip(
                              label: Text('₱$bill'),
                              onPressed: () =>
                                  setState(() => _tender.text = '$bill'),
                            ),
                      ],
                    ),
                    if (_method == accounting.TenderMethod.cash) ...[
                      Text(
                        'Change  ${_money(accounting.pesosFromCents(changeCentavos))}',
                        style: AppTextStyles.price,
                      ),
                    ] else
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: TextField(
                          controller: _reference,
                          decoration: InputDecoration(
                            labelText: _method == accounting.TenderMethod.bank
                                ? 'Bank transfer reference number (optional)'
                                : 'Reference number (optional)',
                          ),
                        ),
                      ),
                  ],
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      if (remaining > 0 &&
                          tendered > 0 &&
                          !completesWithCurrent)
                        Expanded(
                          child: OutlinedButton(
                            onPressed:
                                overpaidNonCash ||
                                    (_isEwallet && !_verifiedCurrentEwallet)
                                ? null
                                : _addCurrentPayment,
                            child: const Text('Add tender'),
                          ),
                        ),
                      if (remaining > 0 &&
                          tendered > 0 &&
                          !completesWithCurrent)
                        const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton(
                          onPressed:
                              overpaidNonCash ||
                                  (_isEwallet && !_verifiedCurrentEwallet)
                              ? null
                              : completesWithCurrent && tendered > 0
                              ? () {
                                  final reference = _reference.text.trim();
                                  _finish(
                                    current: _PaymentLegDraft(
                                      id: const Uuid().v4(),
                                      method: _method,
                                      tenderedCentavos: tendered,
                                      reference: reference.isEmpty
                                          ? null
                                          : reference,
                                    ),
                                  );
                                }
                              : remaining == 0
                              ? _finish
                              : null,
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, 52),
                          ),
                          child: Text(
                            completesWithCurrent
                                ? 'Complete sale'
                                : 'Add payment',
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

enum _ResumeParkedChoice { cancel, replace, parkCurrent }

class _ParkOrderDetails {
  const _ParkOrderDetails({required this.label, this.note});

  final String label;
  final String? note;
}

class _ParkOrderDialog extends StatefulWidget {
  const _ParkOrderDialog({required this.defaultLabel});

  final String defaultLabel;

  @override
  State<_ParkOrderDialog> createState() => _ParkOrderDialogState();
}

class _ParkOrderDialogState extends State<_ParkOrderDialog> {
  final _formKey = GlobalKey<FormState>();
  final _label = TextEditingController();
  final _note = TextEditingController();

  @override
  void initState() {
    super.initState();
    _label.text = widget.defaultLabel;
  }

  @override
  void dispose() {
    _label.dispose();
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Park current order'),
    content: Form(
      key: _formKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextFormField(
            controller: _label,
            autofocus: true,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Order label'),
            validator: (value) => (value ?? '').trim().isEmpty
                ? 'Enter a short order label.'
                : null,
          ),
          TextField(
            controller: _note,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Note (optional)'),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () {
          if (!_formKey.currentState!.validate()) return;
          final note = _note.text.trim();
          Navigator.pop(
            context,
            _ParkOrderDetails(
              label: _label.text.trim(),
              note: note.isEmpty ? null : note,
            ),
          );
        },
        child: const Text('Park order'),
      ),
    ],
  );
}

class _OpenPriceInput {
  const _OpenPriceInput({
    required this.name,
    required this.unitPriceCentavos,
    required this.quantity,
    required this.scPwdEligible,
  });

  final String name;
  final int unitPriceCentavos;
  final double quantity;
  final bool scPwdEligible;
}

class _OpenPriceDialog extends StatefulWidget {
  const _OpenPriceDialog();

  @override
  State<_OpenPriceDialog> createState() => _OpenPriceDialogState();
}

class _OpenPriceDialogState extends State<_OpenPriceDialog> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController(text: 'Open Item');
  final _price = TextEditingController();
  final _quantity = TextEditingController(text: '1');
  bool _scPwdEligible = false;

  @override
  void dispose() {
    _name.dispose();
    _price.dispose();
    _quantity.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Quick Amount / Open Price'),
    content: Form(
      key: _formKey,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              controller: _name,
              autofocus: true,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Item name'),
              validator: (value) =>
                  (value ?? '').trim().isEmpty ? 'Enter an item name.' : null,
            ),
            TextFormField(
              controller: _price,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(
                labelText: 'Unit price',
                prefixText: '₱ ',
              ),
              validator: (value) {
                final amount = double.tryParse(value ?? '');
                if (amount == null ||
                    !amount.isFinite ||
                    amount <= 0 ||
                    (amount * 100).round() <= 0) {
                  return 'Enter a price of at least ₱0.01.';
                }
                return null;
              },
            ),
            TextFormField(
              controller: _quantity,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(labelText: 'Quantity'),
              validator: (value) {
                final quantity = double.tryParse(value ?? '');
                return quantity == null || !quantity.isFinite || quantity <= 0
                    ? 'Quantity must be greater than zero.'
                    : null;
              },
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('SC/PWD eligible'),
              value: _scPwdEligible,
              onChanged: (value) =>
                  setState(() => _scPwdEligible = value ?? false),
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
      FilledButton(
        onPressed: () {
          if (!_formKey.currentState!.validate()) return;
          final amount = accounting.centsFromPesos(double.parse(_price.text));
          Navigator.pop(
            context,
            _OpenPriceInput(
              name: _name.text.trim(),
              unitPriceCentavos: amount,
              quantity: double.parse(_quantity.text),
              scPwdEligible: _scPwdEligible,
            ),
          );
        },
        child: const Text('Add item'),
      ),
    ],
  );
}

class _CartLineNoteDialog extends StatefulWidget {
  const _CartLineNoteDialog({required this.initialValue});

  final String initialValue;

  @override
  State<_CartLineNoteDialog> createState() => _CartLineNoteDialogState();
}

class _CartLineNoteDialogState extends State<_CartLineNoteDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Item note'),
    content: TextField(
      controller: _controller,
      autofocus: true,
      maxLength: 1000,
      maxLines: 3,
      decoration: const InputDecoration(
        labelText: 'Note for this item',
        alignLabelWithHint: true,
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context, ''),
        child: const Text('Clear'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _controller.text.trim()),
        child: const Text('Save note'),
      ),
    ],
  );
}

class _DiscountDialog extends StatefulWidget {
  const _DiscountDialog({required this.title});

  final String title;

  @override
  State<_DiscountDialog> createState() => _DiscountDialogState();
}

class _DiscountDialogState extends State<_DiscountDialog> {
  final _formKey = GlobalKey<FormState>();
  final _value = TextEditingController();
  final _reason = TextEditingController();
  _DiscountKind _kind = _DiscountKind.fixed;

  @override
  void dispose() {
    _value.dispose();
    _reason.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    Navigator.pop(
      context,
      _DiscountSpec(
        kind: _kind,
        value: double.parse(_value.text),
        reason: _reason.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: Form(
      key: _formKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          DropdownButtonFormField<_DiscountKind>(
            initialValue: _kind,
            decoration: const InputDecoration(labelText: 'Discount type'),
            items: const [
              DropdownMenuItem(
                value: _DiscountKind.fixed,
                child: Text('Fixed Peso amount'),
              ),
              DropdownMenuItem(
                value: _DiscountKind.percentage,
                child: Text('Percentage'),
              ),
            ],
            onChanged: (value) {
              if (value != null) setState(() => _kind = value);
            },
          ),
          const SizedBox(height: 8),
          TextFormField(
            controller: _value,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: _kind == _DiscountKind.percentage
                  ? 'Percentage (0–100)'
                  : 'Discount amount',
              prefixText: _kind == _DiscountKind.fixed ? '₱ ' : null,
              suffixText: _kind == _DiscountKind.percentage ? '%' : null,
            ),
            validator: (value) {
              final amount = double.tryParse(value ?? '');
              if (amount == null || !amount.isFinite || amount <= 0) {
                return 'Enter a value greater than zero.';
              }
              if (_kind == _DiscountKind.percentage && amount > 100) {
                return 'Percentage cannot exceed 100.';
              }
              return null;
            },
          ),
          const SizedBox(height: 8),
          TextFormField(
            controller: _reason,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Reason'),
            validator: (value) => (value ?? '').trim().isEmpty
                ? 'A discount reason is required.'
                : null,
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _submit, child: const Text('Apply discount')),
    ],
  );
}

class _ScPwdIdentityDialog extends StatefulWidget {
  const _ScPwdIdentityDialog();

  @override
  State<_ScPwdIdentityDialog> createState() => _ScPwdIdentityDialogState();
}

class _ScPwdIdentityDialogState extends State<_ScPwdIdentityDialog> {
  final _formKey = GlobalKey<FormState>();
  final _id = TextEditingController();
  final _name = TextEditingController();

  @override
  void dispose() {
    _id.dispose();
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    Navigator.pop(
      context,
      _ScPwdIdentity(id: _id.text.trim(), name: _name.text.trim()),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Senior / PWD details'),
    content: Form(
      key: _formKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextFormField(
            controller: _id,
            decoration: const InputDecoration(labelText: 'SC/PWD ID'),
            validator: (value) =>
                (value ?? '').trim().isEmpty ? 'ID is required.' : null,
          ),
          TextFormField(
            controller: _name,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Customer name'),
            validator: (value) =>
                (value ?? '').trim().isEmpty ? 'Name is required.' : null,
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _submit, child: const Text('Continue')),
    ],
  );
}

double _readingNumber(dynamic value) =>
    value is num ? value.toDouble() : double.tryParse('$value') ?? 0;

String _formatReadingMoney(dynamic value) =>
    '₱${_readingNumber(value).toStringAsFixed(2)}';

class _ZReadingScreen extends StatelessWidget {
  const _ZReadingScreen({
    required this.reading,
    required this.settings,
    required this.printerSettings,
    required this.printController,
  });

  final Map<String, dynamic> reading;
  final Map<String, dynamic> settings;
  final Map<String, dynamic> printerSettings;
  final PosPrintController printController;

  @override
  Widget build(BuildContext context) {
    final variance = _readingNumber(reading['cash_variance_total']);
    final semantic =
        Theme.of(context).extension<PosSemanticColors>() ??
        PosSemanticColors.locked;
    final rows = <({String label, String key, bool money, bool prominent})>[
      (
        label: 'Business day',
        key: 'business_date',
        money: false,
        prominent: false,
      ),
      (
        label: 'Z-Reading number',
        key: 'z_reading_number',
        money: false,
        prominent: false,
      ),
      (
        label: 'Transactions',
        key: 'transactions_count',
        money: false,
        prominent: false,
      ),
      (label: 'Gross sales', key: 'gross_sales', money: true, prominent: false),
      (
        label: 'Discounts',
        key: 'discounts_total',
        money: true,
        prominent: false,
      ),
      (label: 'Net sales', key: 'net_sales', money: true, prominent: true),
      (
        label: 'Voided transactions',
        key: 'voided_count',
        money: false,
        prominent: false,
      ),
      (
        label: 'Voided sales',
        key: 'voided_sales_total',
        money: true,
        prominent: false,
      ),
      (label: 'Cash sales', key: 'cash_total', money: true, prominent: false),
      (label: 'GCash', key: 'gcash_total', money: true, prominent: false),
      (label: 'Maya', key: 'maya_total', money: true, prominent: false),
      (
        label: 'Expected cash',
        key: 'expected_cash_total',
        money: true,
        prominent: false,
      ),
      (
        label: 'Actual cash',
        key: 'actual_cash_total',
        money: true,
        prominent: false,
      ),
      (
        label: 'Over / short',
        key: 'cash_variance_total',
        money: true,
        prominent: true,
      ),
      (label: 'Tax regime', key: 'tax_regime', money: false, prominent: false),
      (
        label: 'VATable sales',
        key: 'taxable_sales_total',
        money: true,
        prominent: false,
      ),
      (
        label: 'VAT amount',
        key: 'vat_amount_total',
        money: true,
        prominent: false,
      ),
      (
        label: 'VAT-exempt sales',
        key: 'vat_exempt_sales_total',
        money: true,
        prominent: false,
      ),
      (
        label: 'Zero-rated sales',
        key: 'zero_rated_sales_total',
        money: true,
        prominent: false,
      ),
      (
        label: 'SC/PWD discount',
        key: 'senior_pwd_discount_amount',
        money: true,
        prominent: false,
      ),
      (
        label: 'Cumulative total',
        key: 'cumulative_grand_total',
        money: true,
        prominent: false,
      ),
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('Z-Reading summary')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Text(
                settings['store_name'] as String? ?? 'CA POS',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 18),
              for (final row in rows)
                ListTile(
                  dense: true,
                  title: Text(row.label),
                  trailing: Text(
                    row.money
                        ? _formatReadingMoney(reading[row.key])
                        : '${reading[row.key] ?? '—'}',
                    style:
                        (row.prominent
                                ? Theme.of(context).textTheme.titleMedium
                                : Theme.of(context).textTheme.bodyMedium)
                            ?.copyWith(
                              fontWeight: row.prominent
                                  ? FontWeight.w700
                                  : FontWeight.normal,
                              color: row.key == 'cash_variance_total'
                                  ? variance < 0
                                        ? semantic.danger
                                        : variance > 0
                                        ? semantic.warning
                                        : semantic.positive
                                  : null,
                            ),
                  ),
                ),
              ThermalPrintButton(
                label: 'Print Z-Reading',
                onPrint: () => printController.printShiftReport(
                  report: reading,
                  isClosed: true,
                  storeName: '${settings['store_name'] ?? 'CA POS'}',
                  printerSettings: printerSettings,
                ),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Close Z-Reading'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
