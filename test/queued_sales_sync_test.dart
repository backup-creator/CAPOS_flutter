import 'dart:convert';
import 'dart:typed_data';

import 'package:ca_pos_mobile/core/network/mobile_api.dart';
import 'package:ca_pos_mobile/core/network/queued_sales_sync.dart';
import 'package:ca_pos_mobile/core/persistence/pos_database.dart';
import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('HTTP 429 leaves the queued sale pending for a later retry', () async {
    final database = await PosDatabase.open(databasePath: ':memory:');
    addTearDown(database.close);
    await database.setSingleton('current_shift', {
      'uuid': 'shift-one',
      'status': 'open',
      'opening_cash': 0,
    });
    await database.enqueueSale(
      clientSaleId: 'sale-one',
      shiftId: 'shift-one',
      sale: {
        'client_sale_id': 'sale-one',
        'shift_uuid': 'shift-one',
        'status': 'completed',
        'grand_total': 0,
        'sale_items': <Map<String, dynamic>>[],
        'payments': <Map<String, dynamic>>[],
      },
    );

    final api = MobileApi(
      const FlutterSecureStorage(),
      selectedStoreUuidReader: () async => 'branch-one',
      tokenReader: () async => null,
    );
    api.dio.options.baseUrl = 'http://unit.test/';
    api.dio.httpClientAdapter = _QuotaAdapter();

    await expectLater(
      syncQueuedSales(
        database: database,
        api: api,
        sales: await database.pendingSales(),
      ),
      throwsA(
        isA<DioException>().having(
          (error) => error.response?.statusCode,
          'statusCode',
          429,
        ),
      ),
    );

    expect(await database.pendingCount(), 1);
    expect(
      (await database.pendingSales()).single['client_sale_id'],
      'sale-one',
    );
  });
}

class _QuotaAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString(
    jsonEncode({'message': 'Daily API quota exceeded.'}),
    429,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );

  @override
  void close({bool force = false}) {}
}
