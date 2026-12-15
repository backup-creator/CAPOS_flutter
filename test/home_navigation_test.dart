import 'package:ca_pos_mobile/core/persistence/pos_database.dart';
import 'package:ca_pos_mobile/features/pos/presentation/home_screen.dart';
import 'package:ca_pos_mobile/features/pos/presentation/widgets/pos_navigation_sidebar.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dev.fluttercommunity.plus/connectivity'),
          (_) async => ['wifi'],
        );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(
          const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
          MockStreamHandler.inline(
            onListen: (_, events) => events.success(['wifi']),
          ),
        );
  });

  tearDown(() {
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
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  testWidgets('register lock covers POS, Receipts, and Dashboard', (
    tester,
  ) async {
    _setViewport(tester, const Size(390, 844));
    final database = await _createDatabase(tester);
    addTearDown(() async => tester.runAsync(database.close));
    await _pumpHome(tester, database);

    await tester.tap(find.byTooltip('Lock screen'));
    await tester.pumpAndSettle();
    _expectLocked(tester);
    await _unlock(tester);

    await tester.tap(find.text('Dashboard'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Lock screen'));
    await tester.pumpAndSettle();
    _expectLocked(tester);
    await _unlock(tester);

    await tester.tap(find.text('Receipts'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Lock screen'));
    await tester.pumpAndSettle();
    _expectLocked(tester);
  });

  testWidgets(
    'Back returns secondary tabs to POS and cart prompts all choices',
    (tester) async {
      _setViewport(tester, const Size(390, 844));
      final database = await _createDatabase(tester, withProduct: true);
      addTearDown(() async => tester.runAsync(database.close));
      await _pumpHome(tester, database);

      await tester.tap(find.text('Dashboard'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        0,
      );

      await tester.tap(find.text('Receipts'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        0,
      );

      await tester.tap(find.text('Apple'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Leave the register?'), findsOneWidget);
      expect(find.text('Stay'), findsOneWidget);
      expect(find.text('Park Order'), findsOneWidget);
      expect(find.text('Discard & Exit'), findsOneWidget);

      await tester.tap(find.text('Stay'));
      await tester.pumpAndSettle();
      expect(find.text('Leave the register?'), findsNothing);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Park Order'));
      await tester.pumpAndSettle();
      expect(find.text('Park current order'), findsOneWidget);
      await tester.tap(find.text('Park order'));
      await tester.pumpAndSettle();
      expect(await _pendingCount(tester, database), 0);
    },
  );

  testWidgets('Back discard action requests app exit after clearing the cart', (
    tester,
  ) async {
    _setViewport(tester, const Size(390, 844));
    final database = await _createDatabase(tester, withProduct: true);
    addTearDown(() async => tester.runAsync(database.close));
    await _pumpHome(tester, database);
    var exited = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'SystemNavigator.pop') exited = true;
          return null;
        });

    await tester.tap(find.text('Apple'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard & Exit'));
    await tester.pumpAndSettle();

    expect(exited, isTrue);
    expect(find.text('Leave the register?'), findsNothing);
  });

  testWidgets(
    'navigation adapts from phone drawer to tablet and desktop sidebar',
    (tester) async {
      _setViewport(tester, const Size(390, 844));
      final database = await _createDatabase(tester);
      addTearDown(() async => tester.runAsync(database.close));
      await _pumpHome(tester, database);
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.byType(PosNavigationSidebar), findsNothing);
      expect(tester.takeException(), isNull);

      _setViewport(tester, const Size(760, 900));
      await tester.pumpAndSettle();
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.byType(PosNavigationSidebar), findsOneWidget);
      expect(
        tester
            .widget<PosNavigationSidebar>(find.byType(PosNavigationSidebar))
            .initiallyExpanded,
        isFalse,
      );
      expect(find.byTooltip('Expand navigation'), findsOneWidget);
      expect(tester.takeException(), isNull);

      _setViewport(tester, const Size(1100, 900));
      await tester.pumpAndSettle();
      final sidebar = tester.widget<PosNavigationSidebar>(
        find.byType(PosNavigationSidebar),
      );
      expect(sidebar.initiallyExpanded, isTrue);
      expect(find.byTooltip('Collapse navigation'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('drawer groups role-gated items without duplicate receipts', (
    tester,
  ) async {
    _setViewport(tester, const Size(390, 844));
    final cashierDatabase = await _createDatabase(tester, role: 'cashier');
    addTearDown(() async => tester.runAsync(cashierDatabase.close));
    await _pumpHome(tester, cashierDatabase);
    await tester.tap(find.byTooltip('Open navigation menu'));
    await tester.pumpAndSettle();
    expect(find.text('Manager / Owner Tools'), findsOneWidget);
    expect(find.text('Store Backoffice'), findsNothing);
    expect(find.text('Web Admin Portal'), findsNothing);
    expect(find.text('Catalog & Categories'), findsNothing);
    expect(find.text('Staff & PINs'), findsNothing);
    expect(
      find.descendant(of: find.byType(Drawer), matching: find.text('Receipts')),
      findsNothing,
    );
    expect(find.text('Receipts'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Manager / Owner Tools'), findsNothing);

    final ownerDatabase = await _createDatabase(tester);
    addTearDown(() async => tester.runAsync(ownerDatabase.close));
    await _pumpHome(tester, ownerDatabase);
    await tester.tap(find.byTooltip('Open navigation menu'));
    await tester.pumpAndSettle();
    expect(find.text('Catalog & Categories'), findsOneWidget);
    expect(find.text('Staff & PINs'), findsOneWidget);
    expect(find.text('Backup & Restore'), findsOneWidget);
    expect(find.text('Web Admin Portal'), findsNothing);
  });

  testWidgets('parked-order drawer item opens the existing device-local flow', (
    tester,
  ) async {
    _setViewport(tester, const Size(390, 844));
    final database = await _createDatabase(tester);
    addTearDown(() async => tester.runAsync(database.close));
    await _pumpHome(tester, database);

    await tester.tap(find.byTooltip('Open navigation menu'));
    await tester.pumpAndSettle();
    expect(find.text('Device-local'), findsNWidgets(2));
    await tester.tap(
      find.descendant(
        of: find.byType(Drawer),
        matching: find.text('Parked Orders'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Parked Orders (0)'), findsOneWidget);
    expect(find.text('No parked orders.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Dashboard links to existing shift action sheet', (tester) async {
    _setViewport(tester, const Size(390, 844));
    final database = await _createDatabase(tester);
    addTearDown(() async => tester.runAsync(database.close));
    await _pumpHome(tester, database);

    await tester.tap(find.text('Dashboard').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Shift & cash actions'));
    await tester.pumpAndSettle();

    expect(find.text('X-Reading'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('Web Admin Portal requires an online Cloud management role', () {
    expect(
      shouldShowWebAdminPortal(standalone: false, online: true, role: 'owner'),
      isTrue,
    );
    for (final role in ['cashier', 'tenant_user', '']) {
      expect(
        shouldShowWebAdminPortal(standalone: false, online: true, role: role),
        isFalse,
      );
    }
    expect(
      shouldShowWebAdminPortal(
        standalone: false,
        online: false,
        role: 'tenant_admin',
      ),
      isFalse,
    );
    expect(
      shouldShowWebAdminPortal(standalone: true, online: true, role: 'manager'),
      isFalse,
    );
  });
}

void _setViewport(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
}

Future<PosDatabase> _createDatabase(
  WidgetTester tester, {
  String role = 'owner',
  bool withProduct = false,
}) async {
  late PosDatabase database;
  await tester.runAsync(() async {
    database = await PosDatabase.open(databasePath: ':memory:');
    await database.saveLocalStoreProfile({
      'store_uuid': 'standalone-store',
      'store_name': 'Test Store',
    });
    await database.saveStaff({
      'name': 'Test Owner',
      'role': 'owner',
    }, pin: '1234');
    await database.setSingleton('business_day', {
      'uuid': 'business-day',
      'business_date': '2026-03-14',
    });
    await database.setSingleton('current_shift', {
      'uuid': 'shift-1',
      'cashier_id': 1,
      'cashier_name': role == 'cashier' ? 'Test Cashier' : 'Test Owner',
      'cashier_role': role,
      'status': 'OPEN',
    });
    if (withProduct) {
      await database.saveProduct({
        'name': 'Apple',
        'selling_price': 25,
        'track_inventory': false,
        'stock_qty': 10,
      });
    }
  });
  return database;
}

Future<void> _pumpHome(WidgetTester tester, PosDatabase database) async {
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        home: HomeScreen(
          key: ValueKey(database.hashCode),
          database: database,
          onLoggedOut: (_) {},
        ),
      ),
    ),
  );
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 300)),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 250));
}

Future<void> _unlock(WidgetTester tester) async {
  await tester.tap(find.text('Unlock with PIN'));
  await tester.pumpAndSettle();
  for (final digit in ['1', '2', '3', '4']) {
    await tester.tap(find.widgetWithText(OutlinedButton, digit).last);
    await tester.pump();
  }
  await tester.tap(find.text('Continue'));
  await tester.pumpAndSettle();
}

void _expectLocked(WidgetTester tester) {
  expect(find.text('Register Locked'), findsOneWidget);
  expect(find.byType(NavigationBar), findsNothing);
  expect(find.byType(PosNavigationSidebar), findsNothing);
  expect(find.byTooltip('Open navigation menu'), findsNothing);
}

Future<int> _pendingCount(WidgetTester tester, PosDatabase database) async =>
    await tester.runAsync(database.pendingCount) ?? 0;
