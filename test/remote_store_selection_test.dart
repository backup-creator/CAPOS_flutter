import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:ca_pos_mobile/core/models/remote_store.dart';
import 'package:ca_pos_mobile/core/network/mobile_api.dart';
import 'package:ca_pos_mobile/core/persistence/pos_database.dart';
import 'package:ca_pos_mobile/features/auth/presentation/remote_store_picker_screen.dart';
import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('API base URLs normalize host roots and trailing /api paths', () {
    expect(
      MobileApi.normalizeBaseUrl('https://candera.site'),
      'https://candera.site',
    );
    expect(
      MobileApi.normalizeBaseUrl('https://candera.site/'),
      'https://candera.site',
    );
    expect(
      MobileApi.normalizeBaseUrl('https://candera.site/api/'),
      'https://candera.site',
    );
    expect(
      MobileApi.normalizeBaseUrl('https://candera.site/tenant/api///'),
      'https://candera.site/tenant',
    );
    expect(MobileApi.defaultBaseUrl, MobileApi.localDevelopmentBaseUrl);
  });

  test('401 and 419 clear token and signal an expired session', () async {
    for (final statusCode in [401, 419]) {
      var tokenCleared = false;
      final api = MobileApi(
        const FlutterSecureStorage(),
        selectedStoreUuidReader: () async => null,
        tokenReader: () async => 'expired-token',
        invalidTokenClearer: () async {
          tokenCleared = true;
        },
      );
      addTearDown(api.dispose);
      api.dio.options.baseUrl = 'https://candera.site/';
      api.dio.httpClientAdapter = _RecordingAdapter(statusCode: statusCode);
      final expired = Completer<void>();
      final subscription = api.authenticationExpired.listen((_) {
        if (!expired.isCompleted) expired.complete();
      });
      addTearDown(subscription.cancel);

      DioException? captured;
      try {
        await api.get('auth/me');
      } on DioException catch (error) {
        captured = error;
      }

      expect(captured, isNotNull);
      expect(captured!.response?.statusCode, statusCode);
      expect(captured.requestOptions.extra['authenticationExpired'], isTrue);
      expect(tokenCleared, isTrue);
      await expired.future;
    }
  });

  test('single authorized store is selected automatically', () {
    final stores = [
      const AuthorizedRemoteStore(uuid: 'branch-one', name: 'Branch One'),
    ];

    expect(resolveRemoteStoreSelection(stores, null), 'branch-one');
  });

  test('multiple authorized stores require an explicit picker selection', () {
    final stores = [
      const AuthorizedRemoteStore(uuid: 'branch-one', name: 'Branch One'),
      const AuthorizedRemoteStore(uuid: 'branch-two', name: 'Branch Two'),
    ];

    expect(resolveRemoteStoreSelection(stores, null), isNull);
    expect(resolveRemoteStoreSelection(stores, 'branch-two'), 'branch-two');
  });

  test('authorized store metadata is parsed and old payloads remain valid', () {
    final stores = authorizedStoresFromLogin({
      'stores': [
        {
          'store_uuid': 'branch-one',
          'name': 'Branch One',
          'tenant_uuid': 'workspace-one',
          'tenant_name': 'Coffee Workspace',
          'is_child_workspace': true,
        },
        {'store_uuid': 'branch-two', 'name': 'Branch Two'},
      ],
    });

    expect(stores.first.tenantUuid, 'workspace-one');
    expect(stores.first.tenantName, 'Coffee Workspace');
    expect(stores.first.isChildWorkspace, isTrue);
    expect(stores.last.tenantName, isNull);
    expect(stores.last.isChildWorkspace, isFalse);
    expect(stores.first.toJson()['tenant_name'], 'Coffee Workspace');
  });

  testWidgets('multi-store picker displays selectable store cards', (
    tester,
  ) async {
    String? selectedStore;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () async {
                  selectedStore = await Navigator.of(context).push<String>(
                    MaterialPageRoute<String>(
                      builder: (_) => const RemoteStorePickerScreen(
                        stores: [
                          AuthorizedRemoteStore(
                            uuid: 'branch-one',
                            name: 'Branch One',
                          ),
                          AuthorizedRemoteStore(
                            uuid: 'branch-two',
                            name: 'Branch Two',
                            tenantName: 'Coffee Workspace',
                            isChildWorkspace: true,
                          ),
                        ],
                      ),
                    ),
                  );
                },
                child: const Text('Open picker'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open picker'));
    await tester.pumpAndSettle();
    expect(find.text('Select a store'), findsOneWidget);
    expect(find.text('Branch One'), findsOneWidget);
    expect(find.text('Branch Two'), findsOneWidget);
    expect(find.text('Workspace · Coffee Workspace'), findsOneWidget);

    await tester.tap(find.text('Branch Two'));
    await tester.pumpAndSettle();
    expect(selectedStore, 'branch-two');
  });

  test(
    'store-scoped sync requests include UUID and stamp routes omit it',
    () async {
      final adapter = _RecordingAdapter();
      List<AuthorizedRemoteStore>? refreshedStores;
      final api = MobileApi(
        const FlutterSecureStorage(),
        selectedStoreUuidReader: () async => 'branch-uuid-123',
        tokenReader: () async => null,
        authorizedStoresWriter: (stores) async => refreshedStores = stores,
      );
      api.dio.options.baseUrl = 'http://unit.test/';
      api.dio.httpClientAdapter = adapter;
      addTearDown(api.dispose);

      await api.bootstrap();
      await api.syncSales([
        {'client_sale_id': 'sale-one', 'status': 'completed'},
        {
          'client_sale_id': 'sale-two',
          'store_uuid': 'branch-uuid-456',
          'status': 'completed',
        },
      ]);
      await api.post('shifts/start', data: {'pin': '0000'});
      await api.get('business-day/z-reading-preview');
      await api.syncRefunds([
        {'id': 'refund-one'},
      ]);
      await api.syncPettyCashMovements([
        {'id': 'petty-one'},
      ]);
      await api.syncLoyaltyPoints([
        {'event_key': 'points-one'},
      ]);
      await api.get(
        'loyalty/customers',
        queryParameters: {'search': '09123456789'},
      );
      await api.post(
        'loyalty/customers',
        data: {
          'name': 'Customer One',
          'phone': '09123456789',
          'privacy_consent': true,
        },
      );

      expect(adapter.requests, hasLength(9));
      expect(
        adapter.requests[0]['uri'].queryParameters['store_uuid'],
        'branch-uuid-123',
      );
      expect(refreshedStores?.map((store) => store.uuid), [
        'branch-uuid-123',
        'branch-uuid-456',
      ]);
      final syncBody = jsonDecode(adapter.requests[1]['body']);
      expect(syncBody['store_uuid'], 'branch-uuid-123');
      expect(syncBody['sales'][0]['client_sale_id'], 'sale-one');
      expect(syncBody['sales'][0]['store_uuid'], 'branch-uuid-123');
      expect(syncBody['sales'][1]['store_uuid'], 'branch-uuid-456');
      expect(
        jsonDecode(adapter.requests[2]['body'])['store_uuid'],
        'branch-uuid-123',
      );
      expect(
        adapter.requests[3]['uri'].queryParameters['store_uuid'],
        'branch-uuid-123',
      );
      expect(adapter.requests[4]['uri'].path, '/api/v1/mobile/refunds/sync');
      final refundBody = jsonDecode(adapter.requests[4]['body']);
      expect(refundBody['refunds'].single['store_uuid'], 'branch-uuid-123');
      expect(refundBody.containsKey('store_uuid'), isFalse);
      expect(
        adapter.requests[5]['uri'].path,
        '/api/v1/mobile/drawer/petty-cash/sync',
      );
      final pettyBody = jsonDecode(adapter.requests[5]['body']);
      expect(pettyBody['movements'].single['store_uuid'], 'branch-uuid-123');
      expect(pettyBody.containsKey('store_uuid'), isFalse);
      expect(
        adapter.requests[6]['uri'].path,
        '/api/v1/mobile/loyalty/points/sync',
      );
      expect(
        jsonDecode(adapter.requests[6]['body'])['store_uuid'],
        'branch-uuid-123',
      );
      expect(
        adapter.requests[7]['uri'].queryParameters.containsKey('store_uuid'),
        isFalse,
      );
      expect(
        jsonDecode(adapter.requests[8]['body']).containsKey('store_uuid'),
        isFalse,
      );
    },
  );

  test('cached business day is isolated by remote store UUID', () async {
    final database = await PosDatabase.open(databasePath: ':memory:');
    addTearDown(database.close);

    await database.setBusinessDayForStore('branch-one', {'uuid': 'day-one'});
    await database.setBusinessDayForStore('branch-two', {'uuid': 'day-two'});

    expect(
      (await database.businessDayForStore('branch-one'))?['uuid'],
      'day-one',
    );
    expect(
      (await database.businessDayForStore('branch-two'))?['uuid'],
      'day-two',
    );
  });
}

class _RecordingAdapter implements HttpClientAdapter {
  _RecordingAdapter({this.statusCode = 200});

  final int statusCode;
  final requests = <Map<String, dynamic>>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final body = requestStream == null
        ? ''
        : await utf8.decoder.bind(requestStream).join();
    requests.add({'uri': options.uri, 'body': body});
    return ResponseBody.fromString(
      jsonEncode({
        'ok': true,
        'sales': [],
        'stores': [
          {'store_uuid': 'branch-uuid-123', 'name': 'Branch One'},
          {'store_uuid': 'branch-uuid-456', 'name': 'Branch Two'},
        ],
      }),
      statusCode,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
