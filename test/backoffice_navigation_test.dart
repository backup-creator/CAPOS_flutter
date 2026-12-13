import 'package:ca_pos_mobile/backoffice/local_backoffice_screen.dart';
import 'package:ca_pos_mobile/core/persistence/pos_database.dart';
import 'package:ca_pos_mobile/core/printing/pos_printer_transport.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  testWidgets(
    'Cloud backoffice uses a rail or drawer, never both, and hides backup',
    (tester) async {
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
      addTearDown(() {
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
      });

      late PosDatabase database;
      await tester.runAsync(() async {
        database = await PosDatabase.open(databasePath: ':memory:');
      });
      addTearDown(() async {
        await tester.runAsync(database.close);
      });

      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(900, 900);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: LocalBackofficeScreen(
            database: database,
            printController: PosPrintController(FakePrinterTransport()),
            authorizedBy: const {'id': 1, 'role': 'tenant_admin'},
            standalone: false,
            online: true,
            userRole: 'tenant_admin',
            storeName: 'Cloud Store',
            onSaveWorkspaceSettings: (_) async {},
            onThemeChanged: (_) {},
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byType(NavigationRail), findsOneWidget);
      expect(tester.widget<Scaffold>(find.byType(Scaffold)).drawer, isNull);
      expect(
        find.descendant(
          of: find.byType(NavigationRail),
          matching: find.text('Backup & Restore'),
        ),
        findsNothing,
      );

      tester.view.physicalSize = const Size(700, 900);
      await tester.pumpAndSettle();
      expect(find.byType(NavigationRail), findsNothing);
      expect(tester.widget<Scaffold>(find.byType(Scaffold)).drawer, isNotNull);
      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(Drawer),
          matching: find.text('Backup & Restore'),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
