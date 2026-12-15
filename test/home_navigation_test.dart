import 'package:ca_pos_mobile/core/persistence/pos_database.dart';
import 'package:ca_pos_mobile/backoffice/local_backoffice_screen.dart';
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
    expect(find.text('Settings'), findsNothing);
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
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Backup & Restore'), findsNothing);
    expect(find.text('POS Controls'), findsNothing);
    expect(find.text('Web Admin Portal'), findsNothing);
  });

  testWidgets('parked orders have one contextual register entry point', (
    tester,
  ) async {
    _setViewport(tester, const Size(390, 844));
    final database = await _createDatabase(tester);
    addTearDown(() async => tester.runAsync(database.close));
    await _pumpHome(tester, database);

    expect(find.text('Parked Orders'), findsNothing);
    expect(find.byTooltip('Parked Orders (0)'), findsOneWidget);
    await tester.tap(find.byTooltip('Parked Orders (0)'));
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Parked Orders (0)'), findsOneWidget);
    expect(find.text('No parked orders.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('checkout keeps the action pinned in a compact sheet', (
    tester,
  ) async {
    _setViewport(tester, const Size(1440, 900));
    final database = await _createDatabase(tester, withProduct: true);
    addTearDown(() async => tester.runAsync(database.close));
    await _pumpHome(tester, database);

    await tester.tap(find.text('Apple'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Charge ₱25.00'));
    await tester.pumpAndSettle();

    expect(find.text('Checkout · ₱25.00'), findsOneWidget);
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    await tester.tap(find.text('Exact ₱25.00'));
    await tester.pump();
    expect(find.text('Payment ready'), findsOneWidget);
    expect(find.textContaining('Tendered ₱25.00'), findsOneWidget);
    expect(find.text('Complete sale'), findsOneWidget);
    final actionRect = tester.getRect(find.text('Complete sale'));
    expect(actionRect.bottom, lessThanOrEqualTo(900));
    expect(
      tester.getSize(find.byKey(const ValueKey('checkout-sheet-panel'))).height,
      lessThanOrEqualTo(720),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Settings uses one in-place PIN session across tabs', (
    tester,
  ) async {
    _setViewport(tester, const Size(1440, 1200));
    final database = await _createDatabase(tester);
    addTearDown(() async => tester.runAsync(database.close));
    await _pumpHome(tester, database);

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();

    expect(find.text('SECURE ENTRY'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Settings Locked'), findsOneWidget);
    expect(find.text('Unlock Settings'), findsOneWidget);

    await tester.tap(find.text('Unlock Settings'));
    await tester.pumpAndSettle();
    expect(find.text('SECURE ENTRY'), findsOneWidget);
    for (final digit in ['1', '2', '3', '4']) {
      await tester.tap(find.byTooltip(digit));
      await tester.pump();
    }
    await tester.tap(find.text('Continue'));
    for (var frame = 0; frame < 5; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('SECURE ENTRY'), findsNothing);
    expect(find.byType(LocalBackofficeScreen), findsOneWidget);
    expect(find.byType(PosNavigationSidebar), findsOneWidget);
    expect(find.text('Back to POS'), findsNothing);
    expect(
      tester
          .widget<LocalBackofficeScreen>(find.byType(LocalBackofficeScreen))
          .embedded,
      isTrue,
    );
    expect(find.text('Unlocked · auto-lock in 5 min'), findsOneWidget);
    expect(find.text('Allow negative stock'), findsOneWidget);
    expect(find.text('This device'), findsNothing);
    expect(find.text('Lock Settings'), findsOneWidget);

    await tester.tap(find.text('Store'));
    await tester.pump();
    expect(find.text('Store identity'), findsOneWidget);
    expect(find.text('Allow negative stock'), findsNothing);

    await tester.tap(find.text('Tax & Receipt'));
    await tester.pump();
    expect(find.text('Tax settings'), findsOneWidget);
    expect(find.text('Receipt rules'), findsOneWidget);

    await tester.tap(find.text('Printer & Device'));
    await tester.pump();
    expect(find.text('This device'), findsOneWidget);
    expect(find.text('Store identity'), findsNothing);

    await tester.tap(find.text('Backup & Restore'));
    await tester.pump();
    expect(find.text('Local database backup'), findsOneWidget);
    expect(find.text('SECURE ENTRY'), findsNothing);

    await tester.tap(find.text('Lock Settings'));
    await tester.pump();
    expect(find.text('Settings Locked'), findsOneWidget);
    expect(find.text('Unlock Settings'), findsOneWidget);
    expect(find.text('Local database backup'), findsNothing);

    await tester.tap(find.text('Unlock Settings'));
    await tester.pumpAndSettle();
    expect(find.text('SECURE ENTRY'), findsOneWidget);
    for (final digit in ['1', '2', '3', '4']) {
      await tester.tap(find.byTooltip(digit));
      await tester.pump();
    }
    await tester.tap(find.text('Continue'));
    for (var frame = 0; frame < 5; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    await tester.pump(const Duration(minutes: 5));

    expect(find.text('Settings Locked'), findsOneWidget);
    expect(find.text('SECURE ENTRY'), findsNothing);
    expect(find.byType(PosNavigationSidebar), findsOneWidget);

    await tester.tap(find.text('Unlock Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(find.text('Settings Locked'), findsOneWidget);
    expect(find.text('SECURE ENTRY'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('backgrounding locks Settings without leaving the pane', (
    tester,
  ) async {
    _setViewport(tester, const Size(1440, 1200));
    final database = await _createDatabase(tester);
    addTearDown(() async => tester.runAsync(database.close));
    await _pumpHome(tester, database);

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    for (final digit in ['1', '2', '3', '4']) {
      await tester.tap(find.byTooltip(digit));
      await tester.pump();
    }
    await tester.tap(find.text('Continue'));
    for (var frame = 0; frame < 5; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();

    expect(find.text('Settings Locked'), findsOneWidget);
    expect(find.text('Unlock Settings'), findsOneWidget);
    expect(find.text('Back to POS'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('inventory renders in the persistent POS workspace', (
    tester,
  ) async {
    _setViewport(tester, const Size(1440, 1200));
    final database = await _createDatabase(tester);
    addTearDown(() async => tester.runAsync(database.close));
    await _pumpHome(tester, database);

    await tester.ensureVisible(find.text('Inventory & Stock'));
    await tester.tap(find.text('Inventory & Stock'));
    await tester.pumpAndSettle();

    expect(find.text('SECURE ENTRY'), findsOneWidget);
    for (final digit in ['1', '2', '3', '4']) {
      await tester.tap(find.byTooltip(digit));
      await tester.pump();
    }
    await tester.tap(find.text('Continue'));
    for (var frame = 0; frame < 5; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();

    expect(find.byType(PosNavigationSidebar), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);
    expect(find.text('Back to POS'), findsNothing);
    expect(find.text('Record movement'), findsOneWidget);

    await tester.ensureVisible(find.text('Register').first);
    await tester.tap(find.text('Register').first);
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();

    expect(find.text('Record movement'), findsNothing);
    expect(find.text('Back to POS'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Dashboard shift action opens the main shift workspace', (
    tester,
  ) async {
    _setViewport(tester, const Size(390, 844));
    final database = await _createDatabase(tester);
    addTearDown(() async => tester.runAsync(database.close));
    await _pumpHome(tester, database);

    await tester.tap(find.text('Dashboard').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Shift actions'));
    await tester.pumpAndSettle();

    expect(find.text('My Shift & X-Reading'), findsOneWidget);
    expect(find.text('View X-Reading'), findsOneWidget);
    expect(find.text('Back to Register'), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Back to Register'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      0,
    );
    expect(find.text('View X-Reading'), findsNothing);
  });

  testWidgets('Shift, petty cash, and business day open distinct workflows', (
    tester,
  ) async {
    _setViewport(tester, const Size(1440, 1200));
    final database = await _createDatabase(tester);
    addTearDown(() async => tester.runAsync(database.close));
    await _pumpHome(tester, database);

    await tester.ensureVisible(find.text('My Shift & X-Reading'));
    await tester.tap(find.text('My Shift & X-Reading'));
    await tester.pumpAndSettle();
    expect(find.text('My Shift & X-Reading'), findsNWidgets(2));
    expect(find.text('View X-Reading'), findsOneWidget);
    expect(find.text('End Shift'), findsOneWidget);
    expect(find.text('Cash In · Petty Cash'), findsNothing);
    expect(find.text('Close Business Day · Z-Reading'), findsNothing);
    expect(find.byType(BottomSheet), findsNothing);

    await tester.ensureVisible(find.text('Petty Cash & Drawer'));
    await tester.tap(find.text('Petty Cash & Drawer'));
    await tester.pumpAndSettle();
    expect(find.text('Current drawer balance'), findsOneWidget);
    expect(find.text('Cash In · Petty Cash'), findsOneWidget);
    expect(find.text('Cash Out · Petty Cash'), findsOneWidget);
    expect(find.text('X-Reading'), findsNothing);
    expect(find.text('End Shift'), findsNothing);
    expect(find.byType(BottomSheet), findsNothing);

    await tester.ensureVisible(find.text('Business Day & Z-Reading'));
    await tester.tap(find.text('Business Day & Z-Reading'));
    await tester.pumpAndSettle();
    expect(find.text('End the active shift first'), findsOneWidget);
    expect(find.text('End Shift'), findsOneWidget);
    expect(find.text('Cash In · Petty Cash'), findsNothing);
    expect(find.text('X-Reading'), findsNothing);
    expect(find.byType(BottomSheet), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Standalone petty cash records locally without internet', (
    tester,
  ) async {
    _setViewport(tester, const Size(390, 844));
    final database = await _createDatabase(tester);
    addTearDown(() async => tester.runAsync(database.close));
    await _pumpHome(tester, database);

    await tester.tap(find.byTooltip('Open navigation menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Petty Cash & Drawer'));
    await tester.pumpAndSettle();
    expect(find.text('Current drawer balance'), findsOneWidget);
    await tester.tap(find.text('Cash In · Petty Cash'));
    await tester.pumpAndSettle();

    expect(find.text('Cash In · Petty Cash · Enter PIN'), findsOneWidget);
    for (final digit in ['1', '2', '3', '4']) {
      await tester.tap(find.widgetWithText(OutlinedButton, digit).first);
      await tester.pump();
    }
    await tester.tap(find.text('Verify PIN'));
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();

    expect(find.byType(TextFormField), findsNWidgets(2));
    await tester.enterText(find.byType(TextFormField).at(0), '50');
    await tester.enterText(find.byType(TextFormField).at(1), 'Till change');
    await tester.tap(find.text('Record cash in'));
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();

    expect(find.text('Cash In recorded.'), findsOneWidget);
    expect(find.text('Requires internet connection'), findsNothing);
    final movements = await tester.runAsync(
      () => database.drawerMovements('shift-1'),
    );
    expect(movements, hasLength(1));
    expect(movements!.single['source_type'], 'PETTY_CASH');
    expect(movements.single['amount_centavos'], 5000);
    expect(movements.single['reason'], 'Till change');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Standalone closed day exposes reopen only to Manager Owner', (
    tester,
  ) async {
    _setViewport(tester, const Size(390, 844));
    final database = await _createDatabase(tester, role: 'owner');
    await tester.runAsync(() async {
      await database.setSingleton('business_day', null);
      await database.db.delete(
        'app_data',
        where: 'key = ?',
        whereArgs: ['latest_z_reading'],
      );
      await database.db.insert('app_data', {
        'key': 'latest_z_reading',
        'json': '{"business_date":"2026-12-15","z_reading_number":1}',
      });
    });
    addTearDown(() async => tester.runAsync(database.close));
    await _pumpHome(tester, database);

    expect(find.text('Reopen Business Day'), findsOneWidget);

    final cashierDatabase = await _createDatabase(tester, role: 'cashier');
    await tester.runAsync(() async {
      await cashierDatabase.setSingleton('business_day', null);
      await cashierDatabase.db.delete(
        'app_data',
        where: 'key = ?',
        whereArgs: ['latest_z_reading'],
      );
      await cashierDatabase.db.insert('app_data', {
        'key': 'latest_z_reading',
        'json': '{"business_date":"2026-12-15","z_reading_number":1}',
      });
    });
    addTearDown(() async => tester.runAsync(cashierDatabase.close));
    await _pumpHome(tester, cashierDatabase);
    expect(find.text('Reopen Business Day'), findsNothing);
  });

  testWidgets('Standalone owner can close business day with no active shift', (
    tester,
  ) async {
    _setViewport(tester, const Size(390, 844));
    final database = await _createDatabase(tester);
    await tester.runAsync(() => database.setSingleton('current_shift', null));
    addTearDown(() async => tester.runAsync(database.close));
    await _pumpHome(tester, database);

    expect(find.text('No Active Shift'), findsOneWidget);
    expect(find.text('Start Shift'), findsOneWidget);
    expect(find.text('Close Business Day · Z-Reading'), findsOneWidget);

    await tester.tap(find.text('Close Business Day · Z-Reading'));
    await tester.pumpAndSettle();
    expect(find.text('SECURE ENTRY'), findsOneWidget);
    for (final digit in ['1', '2', '3', '4']) {
      await tester.tap(find.byTooltip(digit));
      await tester.pump();
    }
    await tester.tap(find.text('Continue'));
    for (var frame = 0; frame < 5; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Close local business day?'), findsOneWidget);
    await tester.tap(find.text('Close day'));
    await tester.pumpAndSettle();
    expect(find.text('Z-Reading summary'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Close Business Day'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Close Business Day'));
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Business Day Closed'), findsOneWidget);
    expect(find.text('Reopen Business Day'), findsOneWidget);
    expect(
      await tester.runAsync(() => database.singleton('business_day')),
      isNull,
    );

    await tester.tap(find.text('Reopen Business Day'));
    await tester.pumpAndSettle();
    final reopenDialog = find.byType(AlertDialog).last;
    expect(
      find.descendant(of: reopenDialog, matching: find.text('Reopen reason')),
      findsOneWidget,
    );
    await tester.enterText(
      find.descendant(of: reopenDialog, matching: find.byType(TextField)),
      'Correct a closing entry',
    );
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.text('SECURE ENTRY'), findsOneWidget);
    for (final digit in ['1', '2', '3', '4']) {
      await tester.tap(find.byTooltip(digit));
      await tester.pump();
    }
    await tester.tap(find.text('Continue'));
    for (var frame = 0; frame < 5; frame++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pumpAndSettle();

    expect(find.text('Business day reopened locally.'), findsOneWidget);
    expect(find.text('No Active Shift'), findsOneWidget);
    expect(find.text('Reopen Business Day'), findsNothing);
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
