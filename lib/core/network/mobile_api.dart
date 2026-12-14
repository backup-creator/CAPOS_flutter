import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../models/remote_store.dart';
import '../models/offline_sale.dart';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

Map<String, dynamic> serializeMobileRefundPayload({
  required String id,
  required String originalSaleId,
  required String refundShiftId,
  required int totalRefundCentavos,
  required String reason,
  required int authorizedByUserId,
  required String authorizedByRole,
  required List<Map<String, dynamic>> items,
  required List<Map<String, dynamic>> settlements,
}) {
  final refundItems = items.map((item) {
    final disposition =
        '${item['stock_disposition'] ?? item['stockDisposition'] ?? ''}'
            .toUpperCase();
    if (!{'RESTOCK', 'DAMAGED'}.contains(disposition)) {
      throw ArgumentError.value(disposition, 'stock_disposition');
    }

    return <String, dynamic>{
      'sale_item_id': item['sale_item_id'],
      if (item['product_id'] != null) 'product_id': item['product_id'],
      if (item['variant_id'] != null) 'variant_id': item['variant_id'],
      'quantity': item['quantity'],
      'refund_amount_centavos': item['refund_amount_centavos'],
      'stock_disposition': disposition,
      if (item['is_open_price'] == true) 'is_open_price': true,
    };
  }).toList();

  return {
    'id': id,
    'original_sale_id': originalSaleId,
    'refund_shift_id': refundShiftId,
    'total_refund_centavos': totalRefundCentavos,
    'reason': reason,
    'authorized_by_user_id': authorizedByUserId,
    'authorized_by_role': authorizedByRole,
    'refund_items': refundItems,
    'settlements': settlements,
  };
}

Map<String, dynamic> serializeMobileCategoryPayload(
  Map<String, dynamic> category,
) => _onlyMobileFields(category, const [
  'name',
  'slug',
  'sort_order',
  'is_active',
  'color',
]);

Map<String, dynamic> serializeMobileProductPayload(
  Map<String, dynamic> product, {
  required bool creating,
}) {
  final payload = _onlyMobileFields(product, [
    'name',
    'category_id',
    'sku',
    'barcode',
    'cost_price',
    'selling_price',
    'reorder_level',
    'track_inventory',
    'is_active',
    'tax_category',
    if (creating) 'stock_qty',
  ]);
  if (payload['cost_price'] == null) payload.remove('cost_price');
  return payload;
}

Map<String, dynamic> serializeMobileInventoryAdjustmentPayload(
  Map<String, dynamic> adjustment,
) => _onlyMobileFields(adjustment, const [
  'product_id',
  'type',
  'quantity',
  'direction',
  'reason',
  'batch_number',
  'expiry_date',
]);

Map<String, dynamic> serializeMobileStaffPayload(Map<String, dynamic> staff) {
  final payload = _onlyMobileFields(staff, const [
    'name',
    'email',
    'role',
    'password',
    'is_active',
    'store_uuids',
    'commission_rate',
    'manager_pin',
    'pos_pin',
    'clear_manager_pin',
    'clear_pos_pin',
  ]);
  if (payload.containsKey('role')) {
    payload['role'] = switch (payload['role']) {
      'owner' => 'tenant_admin',
      'cashier' => 'tenant_user',
      final role => role,
    };
  }
  return payload;
}

Map<String, dynamic> serializeMobileStaffPinsPayload(
  Map<String, dynamic> pins,
) => _onlyMobileFields(pins, const [
  'manager_pin',
  'pos_pin',
  'clear_manager_pin',
  'clear_pos_pin',
]);

Map<String, dynamic> _onlyMobileFields(
  Map<String, dynamic> input,
  List<String> fields,
) => {
  for (final field in fields)
    if (input.containsKey(field)) field: input[field],
};

abstract interface class PosRemoteDataSource {
  Uri get serverOrigin;

  Future<void> configureBaseUrl(String value);
  Future<Map<String, dynamic>> login({
    required String email,
    required String password,
    required String deviceName,
  });
  Future<Map<String, dynamic>> bootstrap({String? storeUuid});
  Future<Map<String, dynamic>> patchStoreSettings(
    Map<String, dynamic> settings,
  );
  Future<Map<String, dynamic>> createCategory(Map<String, dynamic> category);
  Future<Map<String, dynamic>> updateCategory(
    int categoryId,
    Map<String, dynamic> category,
  );
  Future<Map<String, dynamic>> deleteCategory(int categoryId);
  Future<Map<String, dynamic>> createProduct(Map<String, dynamic> product);
  Future<Map<String, dynamic>> updateProduct(
    int productId,
    Map<String, dynamic> product,
  );
  Future<Map<String, dynamic>> deleteProduct(int productId);
  Future<Map<String, dynamic>> adjustInventory(Map<String, dynamic> adjustment);
  Future<Map<String, dynamic>> staff();
  Future<Map<String, dynamic>> createStaff(Map<String, dynamic> staff);
  Future<Map<String, dynamic>> updateStaff(
    int userId,
    Map<String, dynamic> staff,
  );
  Future<Map<String, dynamic>> updateStaffPins(
    int userId,
    Map<String, dynamic> pins,
  );
  Future<String?> selectedStoreUuid();
  Future<List<AuthorizedRemoteStore>> authorizedStores();
  Future<void> saveAuthorizedStores(List<AuthorizedRemoteStore> stores);
  Future<void> selectStore(String storeUuid);
  Future<void> clearSelectedStore();
  Future<AdminBridgeSession> requestAdminBridgeUrl({
    required String pin,
    String target = '/dashboard',
  });
  Future<Map<String, dynamic>> post(String path, {Map<String, dynamic>? data});
  Future<Map<String, dynamic>> get(
    String path, {
    Map<String, dynamic>? queryParameters,
  });
  Future<Map<String, dynamic>> syncSales(List<Map<String, dynamic>> sales);
  Future<Map<String, dynamic>> syncRefunds(List<Map<String, dynamic>> refunds);
  Future<Map<String, dynamic>> syncPettyCashMovements(
    List<Map<String, dynamic>> movements,
  );
  Future<Map<String, dynamic>> syncLoyaltyPoints(
    List<Map<String, dynamic>> transactions,
  );
  Stream<void> get authenticationExpired;
}

class MobileApi implements PosRemoteDataSource {
  MobileApi(
    this.storage, {
    Dio? dio,
    Future<String?> Function()? selectedStoreUuidReader,
    Future<String?> Function()? tokenReader,
    Future<void> Function()? invalidTokenClearer,
    this._authorizedStoresWriter,
  }) : dio =
           dio ??
           Dio(
             BaseOptions(
               baseUrl: defaultBaseUrl,
               connectTimeout: const Duration(seconds: 12),
               receiveTimeout: const Duration(seconds: 20),
               headers: const {
                 'Accept': 'application/json',
                 'Content-Type': 'application/json',
               },
             ),
           ),
       _selectedStoreUuidReader =
           selectedStoreUuidReader ??
           (() => storage.read(key: selectedStoreUuidKey)),
       _tokenReader = tokenReader ?? (() => storage.read(key: 'sanctum_token')),
       _invalidTokenClearer =
           invalidTokenClearer ?? (() => storage.delete(key: 'sanctum_token')) {
    this.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          final token = await _tokenReader();
          final isLoginRoute = options.path.endsWith('/auth/login');
          if (!isLoginRoute && token != null && token.isNotEmpty) {
            options.headers['Authorization'] = 'Bearer $token';
          }
          final isStampCustomerRoute = options.path.endsWith(
            '/loyalty/customers',
          );
          final embedsStorePerItem =
              options.path.endsWith('/refunds/sync') ||
              options.path.endsWith('/drawer/petty-cash/sync');
          final isTenantWideBackofficeRoute = RegExp(
            r'/api/v1/mobile/(categories|staff)(/|$)',
          ).hasMatch(options.uri.path);
          if (!isLoginRoute &&
              !isStampCustomerRoute &&
              !embedsStorePerItem &&
              !isTenantWideBackofficeRoute) {
            final storeUuid =
                options.queryParameters['store_uuid']?.toString() ??
                await _selectedStoreUuidReader();
            if (storeUuid != null && storeUuid.isNotEmpty) {
              options.queryParameters['store_uuid'] = storeUuid;
              if (options.data is Map) {
                options.data = <String, dynamic>{
                  ...Map<String, dynamic>.from(options.data as Map),
                  'store_uuid': storeUuid,
                };
              }
            }
          }
          handler.next(options);
        },
        onError: (error, handler) async {
          if (_isAuthenticationExpired(error)) {
            error.requestOptions.extra['authenticationExpired'] = true;
            await _invalidTokenClearer();
            _authenticationExpiredController.add(null);
          } else if (_isInvalidStoreUuidResponse(error)) {
            await clearSelectedStore();
            error.requestOptions.extra['storeSelectionRequired'] = true;
          }
          handler.next(error);
        },
      ),
    );
  }

  static const selectedStoreUuidKey = 'remote_store_uuid';
  static const authorizedStoresKey = 'remote_authorized_stores';
  static const productionBaseUrl = 'https://candera.site';
  static const localDevelopmentBaseUrl = 'http://10.0.2.2:8000';
  static const defaultBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: kReleaseMode ? productionBaseUrl : localDevelopmentBaseUrl,
  );
  static const adminTargets = {
    '/dashboard',
    '/products',
    '/inventory',
    '/sales',
    '/reports',
    '/settings',
  };
  final FlutterSecureStorage storage;
  final Dio dio;
  final Future<String?> Function() _selectedStoreUuidReader;
  final Future<String?> Function() _tokenReader;
  final Future<void> Function() _invalidTokenClearer;
  final Future<void> Function(List<AuthorizedRemoteStore>)?
  _authorizedStoresWriter;
  final _authenticationExpiredController = StreamController<void>.broadcast();

  @override
  Stream<void> get authenticationExpired =>
      _authenticationExpiredController.stream;

  @override
  Uri get serverOrigin {
    final server = Uri.parse(dio.options.baseUrl);
    return Uri(
      scheme: server.scheme,
      host: server.host,
      port: server.hasPort ? server.port : null,
    );
  }

  @override
  Future<void> configureBaseUrl(String value) async {
    final normalized = normalizeBaseUrl(value);
    dio.options.baseUrl = '$normalized/';
    await storage.write(key: 'server_url', value: normalized);
  }

  static String normalizeBaseUrl(String value) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null ||
        !uri.hasScheme ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      throw const FormatException(
        'Enter a valid http:// or https:// server URL.',
      );
    }
    if (kReleaseMode && uri.scheme != 'https') {
      throw const FormatException(
        'Production builds require an HTTPS server URL.',
      );
    }
    var path = uri.path.replaceFirst(RegExp(r'/+$'), '');
    if (RegExp(r'/api$', caseSensitive: false).hasMatch(path)) {
      path = path.substring(0, path.length - '/api'.length);
    }
    path = path.replaceFirst(RegExp(r'/+$'), '');
    return uri.replace(path: path).toString().replaceFirst(RegExp(r'/+$'), '');
  }

  static bool _isAuthenticationExpired(DioException error) =>
      error.response?.statusCode == 401 || error.response?.statusCode == 419;

  void dispose() => _authenticationExpiredController.close();

  @override
  Future<Map<String, dynamic>> login({
    required String email,
    required String password,
    required String deviceName,
  }) async {
    final response = await dio.post<Map<String, dynamic>>(
      'api/v1/mobile/auth/login',
      data: {'email': email, 'password': password, 'device_name': deviceName},
    );
    return response.data!;
  }

  @override
  Future<Map<String, dynamic>> bootstrap({String? storeUuid}) async {
    final selected = storeUuid ?? await selectedStoreUuid();
    if (selected == null || selected.isEmpty) {
      throw StateError('Select an authorized store before loading POS data.');
    }
    final response = (await dio.get<Map<String, dynamic>>(
      'api/v1/mobile/bootstrap',
      queryParameters: {'store_uuid': selected},
    )).data!;
    final stores = authorizedStoresFromLogin(response);
    final writer = _authorizedStoresWriter;
    if (writer == null) {
      await saveAuthorizedStores(stores);
    } else {
      await writer(stores);
    }
    return response;
  }

  @override
  Future<Map<String, dynamic>> patchStoreSettings(
    Map<String, dynamic> settings,
  ) async {
    final storeUuid = await selectedStoreUuid();
    if (storeUuid == null || storeUuid.isEmpty) {
      throw StateError(
        'Select an authorized store before saving workspace settings.',
      );
    }

    return (await dio.patch<Map<String, dynamic>>(
      'api/v1/mobile/store-settings',
      data: {...settings, 'store_uuid': storeUuid},
    )).data!;
  }

  @override
  Future<Map<String, dynamic>> createCategory(
    Map<String, dynamic> category,
  ) async => (await dio.post<Map<String, dynamic>>(
    'api/v1/mobile/categories',
    data: serializeMobileCategoryPayload(category),
  )).data!;

  @override
  Future<Map<String, dynamic>> updateCategory(
    int categoryId,
    Map<String, dynamic> category,
  ) async => (await dio.patch<Map<String, dynamic>>(
    'api/v1/mobile/categories/$categoryId',
    data: serializeMobileCategoryPayload(category),
  )).data!;

  @override
  Future<Map<String, dynamic>> deleteCategory(int categoryId) async =>
      (await dio.delete<Map<String, dynamic>>(
        'api/v1/mobile/categories/$categoryId',
      )).data!;

  @override
  Future<Map<String, dynamic>> createProduct(
    Map<String, dynamic> product,
  ) async {
    final storeUuid = await _requireSelectedStoreUuid();

    return (await dio.post<Map<String, dynamic>>(
      'api/v1/mobile/products',
      data: {
        ...serializeMobileProductPayload(product, creating: true),
        'store_uuid': storeUuid,
      },
    )).data!;
  }

  @override
  Future<Map<String, dynamic>> updateProduct(
    int productId,
    Map<String, dynamic> product,
  ) async {
    final storeUuid = await _requireSelectedStoreUuid();

    return (await dio.patch<Map<String, dynamic>>(
      'api/v1/mobile/products/$productId',
      data: {
        ...serializeMobileProductPayload(product, creating: false),
        'store_uuid': storeUuid,
      },
    )).data!;
  }

  @override
  Future<Map<String, dynamic>> deleteProduct(int productId) async =>
      (await dio.delete<Map<String, dynamic>>(
        'api/v1/mobile/products/$productId',
      )).data!;

  @override
  Future<Map<String, dynamic>> adjustInventory(
    Map<String, dynamic> adjustment,
  ) async {
    final storeUuid = await _requireSelectedStoreUuid();

    return (await dio.post<Map<String, dynamic>>(
      'api/v1/mobile/inventory/adjust',
      data: {
        ...serializeMobileInventoryAdjustmentPayload(adjustment),
        'store_uuid': storeUuid,
      },
    )).data!;
  }

  @override
  Future<Map<String, dynamic>> staff() async =>
      (await dio.get<Map<String, dynamic>>('api/v1/mobile/staff')).data!;

  @override
  Future<Map<String, dynamic>> createStaff(Map<String, dynamic> staff) async =>
      (await dio.post<Map<String, dynamic>>(
        'api/v1/mobile/staff',
        data: serializeMobileStaffPayload(staff),
      )).data!;

  @override
  Future<Map<String, dynamic>> updateStaff(
    int userId,
    Map<String, dynamic> staff,
  ) async => (await dio.patch<Map<String, dynamic>>(
    'api/v1/mobile/staff/$userId',
    data: serializeMobileStaffPayload(staff),
  )).data!;

  @override
  Future<Map<String, dynamic>> updateStaffPins(
    int userId,
    Map<String, dynamic> pins,
  ) async => (await dio.patch<Map<String, dynamic>>(
    'api/v1/mobile/staff/$userId/pin',
    data: serializeMobileStaffPinsPayload(pins),
  )).data!;

  @override
  Future<String?> selectedStoreUuid() => _selectedStoreUuidReader();

  @override
  Future<List<AuthorizedRemoteStore>> authorizedStores() async {
    final value = await storage.read(key: authorizedStoresKey);
    if (value == null || value.isEmpty) return const [];
    final decoded = jsonDecode(value);
    if (decoded is! List) {
      throw const FormatException('Saved authorized stores are invalid.');
    }
    return decoded.whereType<Map>().map(AuthorizedRemoteStore.fromMap).toList();
  }

  @override
  Future<void> saveAuthorizedStores(List<AuthorizedRemoteStore> stores) =>
      storage.write(
        key: authorizedStoresKey,
        value: jsonEncode(stores.map((store) => store.toJson()).toList()),
      );

  @override
  Future<void> selectStore(String storeUuid) async {
    final normalized = storeUuid.trim();
    if (normalized.isEmpty) {
      throw ArgumentError.value(storeUuid, 'storeUuid');
    }
    await storage.write(key: selectedStoreUuidKey, value: normalized);
  }

  @override
  Future<void> clearSelectedStore() =>
      storage.delete(key: selectedStoreUuidKey);

  bool _isInvalidStoreUuidResponse(DioException error) {
    if (error.response?.statusCode != 422) return false;
    final body = error.response?.data;
    if (body is! Map) return false;
    final message = '${body['message'] ?? ''}'.toLowerCase();
    final errors = body['errors'];
    final hasStoreUuidError =
        errors is Map &&
        errors.keys.any((key) => '$key'.toLowerCase() == 'store_uuid');
    final mentionsStore =
        message.contains('store_uuid') || message.contains('store');
    final indicatesInvalidSelection =
        message.contains('missing') ||
        message.contains('required') ||
        message.contains('unauthorized') ||
        message.contains('unauthorised') ||
        message.contains('not authorized') ||
        message.contains('not authorised') ||
        message.contains('not found') ||
        message.contains('invalid');
    return hasStoreUuidError || (mentionsStore && indicatesInvalidSelection);
  }

  @override
  Future<AdminBridgeSession> requestAdminBridgeUrl({
    required String pin,
    String target = '/dashboard',
  }) async {
    if (!adminTargets.contains(target)) {
      throw ArgumentError.value(target, 'target', 'Unsupported admin target');
    }
    final response = await dio.post<Map<String, dynamic>>(
      'api/v1/mobile/admin-bridge-token',
      data: {'pin': pin, 'target': target},
    );
    final data = response.data;
    final bridgeUrl = data?['bridge_url'];
    final expiresIn = data?['expires_in'];
    if (bridgeUrl is! String || expiresIn is! num || expiresIn <= 0) {
      throw const FormatException('The server returned an invalid admin link.');
    }
    return AdminBridgeSession(
      url: resolveAdminBridgeUrl(bridgeUrl, serverOrigin),
      expiresIn: Duration(seconds: expiresIn.toInt()),
    );
  }

  static Uri resolveAdminBridgeUrl(String bridgeUrl, Uri configuredOrigin) {
    final parsed = Uri.tryParse(bridgeUrl);
    if (parsed == null ||
        !parsed.hasScheme ||
        parsed.host.isEmpty ||
        parsed.userInfo.isNotEmpty ||
        (parsed.scheme != 'http' && parsed.scheme != 'https')) {
      throw const FormatException('The server returned an invalid admin link.');
    }
    final isLoopback =
        parsed.host == '127.0.0.1' ||
        parsed.host == 'localhost' ||
        parsed.host == '::1';
    final resolved = isLoopback && _isLanOrEmulatorHost(configuredOrigin.host)
        ? parsed.replace(
            scheme: configuredOrigin.scheme,
            host: configuredOrigin.host,
            port: configuredOrigin.hasPort ? configuredOrigin.port : null,
          )
        : parsed;
    if (resolved.scheme != configuredOrigin.scheme ||
        resolved.host != configuredOrigin.host ||
        resolved.port != configuredOrigin.port) {
      throw const FormatException(
        'The admin link does not match the configured server origin.',
      );
    }
    return resolved;
  }

  static bool _isLanOrEmulatorHost(String host) {
    final parts = host.split('.');
    if (parts.length != 4) return false;
    final octets = <int>[];
    for (final part in parts) {
      final octet = int.tryParse(part);
      if (octet == null || octet < 0 || octet > 255) return false;
      octets.add(octet);
    }
    return octets[0] == 10 ||
        (octets[0] == 192 && octets[1] == 168) ||
        (octets[0] == 172 && octets[1] >= 16 && octets[1] <= 31);
  }

  @override
  Future<Map<String, dynamic>> post(
    String path, {
    Map<String, dynamic>? data,
  }) async => (await dio.post<Map<String, dynamic>>(
    'api/v1/mobile/$path',
    data: data,
  )).data!;

  @override
  Future<Map<String, dynamic>> get(
    String path, {
    Map<String, dynamic>? queryParameters,
  }) async => (await dio.get<Map<String, dynamic>>(
    'api/v1/mobile/$path',
    queryParameters: queryParameters,
  )).data!;

  @override
  Future<Map<String, dynamic>> syncSales(
    List<Map<String, dynamic>> sales,
  ) async {
    final storeUuid = await selectedStoreUuid();
    if (storeUuid == null || storeUuid.isEmpty) {
      throw StateError('Select an authorized store before syncing sales.');
    }
    return post(
      'sales/sync',
      data: {
        'store_uuid': storeUuid,
        'sales': sales.map((sale) {
          final saleStoreUuid = sale['store_uuid']?.toString().trim();
          return {
            ...sanitizeSalePayload(sale),
            'store_uuid': saleStoreUuid == null || saleStoreUuid.isEmpty
                ? storeUuid
                : saleStoreUuid,
          };
        }).toList(),
      },
    );
  }

  @override
  Future<Map<String, dynamic>> syncRefunds(
    List<Map<String, dynamic>> refunds,
  ) async {
    final storeUuid = await _requireSelectedStoreUuid();
    return post(
      'refunds/sync',
      data: {
        'refunds': refunds
            .map((refund) => {...refund, 'store_uuid': storeUuid})
            .toList(),
      },
    );
  }

  @override
  Future<Map<String, dynamic>> syncPettyCashMovements(
    List<Map<String, dynamic>> movements,
  ) async {
    final storeUuid = await _requireSelectedStoreUuid();
    return post(
      'drawer/petty-cash/sync',
      data: {
        'movements': movements
            .map((movement) => {...movement, 'store_uuid': storeUuid})
            .toList(),
      },
    );
  }

  @override
  Future<Map<String, dynamic>> syncLoyaltyPoints(
    List<Map<String, dynamic>> transactions,
  ) async {
    final storeUuid = await _requireSelectedStoreUuid();
    return post(
      'loyalty/points/sync',
      data: {'store_uuid': storeUuid, 'transactions': transactions},
    );
  }

  Future<String> _requireSelectedStoreUuid() async {
    final storeUuid = await selectedStoreUuid();
    if (storeUuid == null || storeUuid.isEmpty) {
      throw StateError('Select an authorized store before making changes.');
    }
    return storeUuid;
  }
}

class AdminBridgeSession {
  const AdminBridgeSession({required this.url, required this.expiresIn});

  final Uri url;
  final Duration expiresIn;
}
