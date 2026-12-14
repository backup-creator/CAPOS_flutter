import 'dart:convert';

import 'package:ca_pos_mobile/backoffice/local_backoffice_screen.dart';
import 'package:ca_pos_mobile/core/network/mobile_api.dart';
import 'package:ca_pos_mobile/core/persistence/pos_database.dart';
import 'package:ca_pos_mobile/core/printing/pos_printer_transport.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  testWidgets(
    'Owner capability flags enable all Cloud backoffice write areas',
    (tester) async {
      _mockConnectivity(online: true);
      addTearDown(_clearConnectivityMocks);
      final database = await _openDatabase(tester);
      addTearDown(() => tester.runAsync(database.close));
      final api = _createApi();
      addTearDown(api.dispose);
      final adapter = _BackofficeAdapter();
      api.dio.httpClientAdapter = adapter;

      await _pumpScreen(
        tester,
        database: database,
        api: api,
        online: true,
        permissions: const {
          'can_manage_catalog': true,
          'can_adjust_stock': true,
          'can_manage_staff': true,
        },
      );

      expect(_button(tester, 'Add product').onPressed, isNotNull);
      final rail = tester.widget<NavigationRail>(find.byType(NavigationRail));
      rail.onDestinationSelected!(LocalBackofficeSection.categories.index);
      await tester.pumpAndSettle();
      expect(_button(tester, 'Add category').onPressed, isNotNull);
      rail.onDestinationSelected!(LocalBackofficeSection.stockIn.index);
      await tester.pumpAndSettle();
      expect(_button(tester, 'Record movement').onPressed, isNotNull);
      rail.onDestinationSelected!(LocalBackofficeSection.staff.index);
      await tester.pumpAndSettle();
      expect(_button(tester, 'Add staff').onPressed, isNotNull);
      expect(adapter.paths, contains('/api/v1/mobile/staff'));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Cashier capability flags keep Cloud write controls read-only', (
    tester,
  ) async {
    _mockConnectivity(online: true);
    addTearDown(_clearConnectivityMocks);
    final database = await _openDatabase(tester);
    addTearDown(() => tester.runAsync(database.close));

    await _pumpScreen(
      tester,
      database: database,
      online: true,
      permissions: const {
        'can_manage_catalog': false,
        'can_adjust_stock': false,
        'can_manage_staff': false,
      },
    );

    expect(_button(tester, 'Add product').onPressed, isNull);
    expect(find.text('Managed by Owner/Admin'), findsOneWidget);
    final rail = tester.widget<NavigationRail>(find.byType(NavigationRail));
    rail.onDestinationSelected!(LocalBackofficeSection.categories.index);
    await tester.pumpAndSettle();
    expect(_button(tester, 'Add category').onPressed, isNull);
    rail.onDestinationSelected!(LocalBackofficeSection.stockIn.index);
    await tester.pumpAndSettle();
    expect(_button(tester, 'Record movement').onPressed, isNull);
    rail.onDestinationSelected!(LocalBackofficeSection.staff.index);
    await tester.pumpAndSettle();
    expect(_button(tester, 'Add staff').onPressed, isNull);
  });

  testWidgets(
    'Offline Cloud backoffice blocks writes with an online-required notice',
    (tester) async {
      _mockConnectivity(online: false);
      addTearDown(_clearConnectivityMocks);
      final database = await _openDatabase(tester);
      addTearDown(() => tester.runAsync(database.close));

      await _pumpScreen(
        tester,
        database: database,
        online: false,
        permissions: const {
          'can_manage_catalog': true,
          'can_adjust_stock': true,
          'can_manage_staff': true,
        },
      );

      expect(
        find.text('Internet connection required for Cloud backoffice changes.'),
        findsOneWidget,
      );
      expect(_button(tester, 'Add product').onPressed, isNull);
    },
  );

  testWidgets('Standalone local category editing remains enabled offline', (
    tester,
  ) async {
    final database = await _openDatabase(tester);
    addTearDown(() => tester.runAsync(database.close));

    await _pumpScreen(
      tester,
      database: database,
      standalone: true,
      online: false,
      permissions: const {},
    );
    final rail = tester.widget<NavigationRail>(find.byType(NavigationRail));
    rail.onDestinationSelected!(LocalBackofficeSection.categories.index);
    await tester.pumpAndSettle();
    expect(_button(tester, 'Add category').onPressed, isNotNull);
    await tester.tap(find.text('Add category'));
    await tester.pumpAndSettle();
    expect(find.text('Add category'), findsNWidgets(2));
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is TextField && widget.decoration?.labelText == 'Name',
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });
}

FilledButton _button(WidgetTester tester, String label) =>
    tester.widget<FilledButton>(find.widgetWithText(FilledButton, label));

Future<PosDatabase> _openDatabase(WidgetTester tester) async {
  late PosDatabase database;
  await tester.runAsync(() async {
    database = await PosDatabase.open(databasePath: ':memory:');
  });
  return database;
}

MobileApi _createApi() {
  final api = MobileApi(
    const FlutterSecureStorage(),
    selectedStoreUuidReader: () async => 'store-uuid',
    tokenReader: () async => null,
  );
  api.dio.options.baseUrl = 'https://candera.site/';
  return api;
}

Future<void> _pumpScreen(
  WidgetTester tester, {
  required PosDatabase database,
  required bool online,
  required Map<String, dynamic> permissions,
  bool standalone = false,
  MobileApi? api,
  Future<void> Function()? onRefreshCloudBootstrap,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1200, 900);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: LocalBackofficeScreen(
        database: database,
        printController: PosPrintController(_FakePrinterTransport()),
        authorizedBy: const {'id': 1, 'role': 'tenant_admin'},
        standalone: standalone,
        online: online,
        userRole: 'tenant_admin',
        storeName: 'Test Store',
        permissions: permissions,
        api: api,
        onRefreshCloudBootstrap:
            onRefreshCloudBootstrap ?? (api == null ? null : () async {}),
        onSaveWorkspaceSettings: (_) async {},
        onThemeChanged: (_) {},
      ),
    ),
  );
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 150)),
  );
  await tester.pumpAndSettle();
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

void _mockConnectivity({required bool online}) {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    const MethodChannel('dev.fluttercommunity.plus/connectivity'),
    (_) async => online ? ['wifi'] : ['none'],
  );
  messenger.setMockStreamHandler(
    const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
    MockStreamHandler.inline(
      onListen: (_, events) => events.success(online ? ['wifi'] : ['none']),
    ),
  );
}

void _clearConnectivityMocks() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    const MethodChannel('dev.fluttercommunity.plus/connectivity'),
    null,
  );
  messenger.setMockStreamHandler(
    const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
    null,
  );
}

class _BackofficeAdapter implements HttpClientAdapter {
  final paths = <String>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (requestStream != null) {
      await utf8.decoder.bind(requestStream).join();
    }
    paths.add(options.uri.path);
    return ResponseBody.fromString(
      jsonEncode({
        'staff': const [],
        'stores': const [
          {'store_uuid': 'store-uuid', 'name': 'Test Store'},
        ],
      }),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _FakePrinterTransport implements PosPrinterTransport {
  @override
  Future<void> printBytes({
    required String transport,
    required String target,
    required List<int> bytes,
  }) async {}

  @override
  Future<List<PosPrinterDevice>> discoverPrinters(String transport) async =>
      const [];

  @override
  Future<void> sendDrawerKick({
    required String transport,
    required String target,
    required int pin,
  }) async {}
}
