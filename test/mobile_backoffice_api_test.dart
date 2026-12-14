import 'dart:convert';
import 'dart:typed_data';

import 'package:ca_pos_mobile/core/network/mobile_api.dart';
import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('backoffice API methods use the server contract payloads', () async {
    final api = MobileApi(
      const FlutterSecureStorage(),
      selectedStoreUuidReader: () async => 'store-uuid',
      tokenReader: () async => null,
    );
    addTearDown(api.dispose);
    api.dio.options.baseUrl = 'https://candera.site/';
    final adapter = _BackofficeAdapter();
    api.dio.httpClientAdapter = adapter;

    await api.createCategory({
      'name': 'Cold drinks',
      'color': '#64748b',
      'ignored': 'not part of the API',
    });
    await api.updateCategory(4, {'name': 'Drinks', 'color': '#22c55e'});
    await api.deleteCategory(4);
    await api.createProduct({
      'name': 'Coffee',
      'category_id': 4,
      'cost_price': null,
      'selling_price': 25,
      'stock_qty': 8,
      'variants': const [],
    });
    await api.updateProduct(8, {
      'name': 'Coffee',
      'selling_price': 30,
      'stock_qty': 99,
    });
    await api.deleteProduct(8);
    await api.adjustInventory({
      'product_id': 8,
      'type': 'adjustment',
      'direction': 'in',
      'quantity': 2,
      'reason': 'Count correction',
      'unit_cost': 999,
    });
    await api.staff();
    await api.createStaff({
      'name': 'Cashier',
      'email': 'cashier@example.test',
      'role': 'cashier',
      'password': 'temporary-password',
      'store_uuids': const ['store-uuid'],
      'ignored': true,
    });
    await api.updateStaff(12, {
      'name': 'Cashier',
      'email': 'cashier@example.test',
      'role': 'tenant_user',
      'store_uuids': const ['store-uuid'],
      'is_active': true,
    });
    await api.updateStaffPins(12, {
      'pos_pin': '1234',
      'clear_manager_pin': false,
      'ignored': 'not allowed',
    });

    expect(adapter.requests.map((request) => request['path']).toList(), [
      '/api/v1/mobile/categories',
      '/api/v1/mobile/categories/4',
      '/api/v1/mobile/categories/4',
      '/api/v1/mobile/products',
      '/api/v1/mobile/products/8',
      '/api/v1/mobile/products/8',
      '/api/v1/mobile/inventory/adjust',
      '/api/v1/mobile/staff',
      '/api/v1/mobile/staff',
      '/api/v1/mobile/staff/12',
      '/api/v1/mobile/staff/12/pin',
    ]);
    expect(adapter.requests.map((request) => request['method']).toList(), [
      'POST',
      'PATCH',
      'DELETE',
      'POST',
      'PATCH',
      'DELETE',
      'POST',
      'GET',
      'POST',
      'PATCH',
      'PATCH',
    ]);
    expect(adapter.requests[0]['body'], {
      'name': 'Cold drinks',
      'color': '#64748b',
    });
    expect(adapter.requests[0]['query'], isEmpty);
    expect(adapter.requests[1]['body'], {'name': 'Drinks', 'color': '#22c55e'});
    expect(adapter.requests[2]['query'], isEmpty);
    expect(adapter.requests[3]['body'], {
      'name': 'Coffee',
      'category_id': 4,
      'selling_price': 25,
      'stock_qty': 8,
      'store_uuid': 'store-uuid',
    });
    expect(adapter.requests[4]['body'], {
      'name': 'Coffee',
      'selling_price': 30,
      'store_uuid': 'store-uuid',
    });
    expect(adapter.requests[6]['body'], {
      'product_id': 8,
      'type': 'adjustment',
      'quantity': 2,
      'direction': 'in',
      'reason': 'Count correction',
      'store_uuid': 'store-uuid',
    });
    expect(adapter.requests[7]['query'], isEmpty);
    expect(adapter.requests[8]['body'], {
      'name': 'Cashier',
      'email': 'cashier@example.test',
      'role': 'tenant_user',
      'password': 'temporary-password',
      'store_uuids': ['store-uuid'],
    });
    expect(adapter.requests[9]['body'], {
      'name': 'Cashier',
      'email': 'cashier@example.test',
      'role': 'tenant_user',
      'store_uuids': ['store-uuid'],
      'is_active': true,
    });
    expect(adapter.requests[10]['body'], {
      'pos_pin': '1234',
      'clear_manager_pin': false,
    });
    expect(adapter.requests[10]['query'], isEmpty);
  });
}

class _BackofficeAdapter implements HttpClientAdapter {
  final requests = <Map<String, dynamic>>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final body = requestStream == null
        ? null
        : jsonDecode(await utf8.decoder.bind(requestStream).join());
    requests.add({
      'path': options.uri.path,
      'method': options.method,
      'query': Map<String, dynamic>.from(options.queryParameters),
      'body': body,
    });

    return ResponseBody.fromString(
      jsonEncode({'staff': const [], 'stores': const []}),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
