import 'dart:io';

import 'package:ca_pos_mobile/backoffice/local_backoffice_screen.dart';
import 'package:ca_pos_mobile/core/persistence/pos_database.dart';
import 'package:ca_pos_mobile/core/printing/pos_printer_transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  testWidgets(
    'Premium Cloud bootstrap entitlements survive opening Cloud backoffice',
    timeout: const Timeout(Duration(seconds: 60)),
    (tester) async {
      late Directory directory;
      late PosDatabase database;
      await tester.runAsync(() async {
        directory = await Directory.systemTemp.createTemp(
          'ca_pos_cloud_entitlements_',
        );
        database = await PosDatabase.open(
          databasePath: path.join(directory.path, 'cloud.db'),
        );
      });
      addTearDown(() async {
        await tester.runAsync(() async {
          await database.close();
          await directory.delete(recursive: true);
        });
      });
      const bootstrap = <String, dynamic>{
        'tenant': {'id': 8, 'name': 'Premium Store'},
        'entitlements': {
          'plan': {
            'id': 3,
            'name': 'Premium',
            'slug': 'premium',
            'code': 'cloud_premium',
          },
          'features': {'multi_branch': true, 'premium_themes': true},
          'limits': {'max_stores': 3},
          'available_modules': ['retail', 'cafe', 'restaurant'],
          'enabled_modules': ['retail', 'cafe'],
          'archetype_modules': ['retail', 'cafe'],
        },
        'subscription': {'status': 'active', 'cancel_at_period_end': false},
        'store_settings': {
          'store_uuid': 'cloud-store-uuid',
          'store_name': 'Premium Store',
          'store_mode': 'retail',
          'updated_at': '2026-01-01T00:00:00+00:00',
          'allow_negative_stock': true,
          'require_pin_for_line_void': false,
          'vat_registered': true,
          'vat_rate': 10.5,
          'tax_regime': 'VAT_REGISTERED',
          'payment_config': {
            'cash': {'enabled': true},
          },
        },
        'receipt_settings': {
          'store_name': 'Premium Store',
          'receipt_tin': 'TIN-123456',
          'receipt_header_note': 'Thank you for shopping locally',
          'receipt_paper_width': '58mm',
          'receipt_footer_note': 'See you again',
        },
        'stores': [
          {'store_uuid': 'cloud-store-uuid', 'name': 'Premium Store'},
        ],
        'categories': <Map<String, dynamic>>[],
        'products': <Map<String, dynamic>>[],
        'staff': <Map<String, dynamic>>[],
        'loyalty_customers': <Map<String, dynamic>>[],
        'loyalty_program': null,
        'business_day': null,
        'current_shift': null,
        'latest_z_reading': null,
      };
      await tester.runAsync(
        () => database.hydrate(bootstrap, storeUuid: 'cloud-store-uuid'),
      );

      final persistedEntitlements = await tester.runAsync(
        () => database.appData('entitlements'),
      );
      final cloudEntitlements = await tester.runAsync(
        database.cloudEntitlements,
      );
      expect(cloudEntitlements?.planSlug, 'premium');
      expect(cloudEntitlements?.enabledModules, ['retail', 'cafe']);
      final subscription = await tester.runAsync(
        () => database.appData('subscription'),
      );
      expect(subscription?['status'], 'active');
      final verification = await tester.runAsync(database.verifyLicense);
      expect(verification?.isPro, isFalse);
      final localEntitlements = await tester.runAsync(
        database.currentEntitlements,
      );
      expect(localEntitlements?.isFree, isTrue);
      expect(
        await tester.runAsync(() => database.appData('entitlements')),
        persistedEntitlements,
      );
      await tester.runAsync(() async {
        await expectLater(
          database.activateLicense('CAPOS1.not-a-cloud-license'),
          throwsStateError,
        );
      });

      Map<String, dynamic>? submittedSettings;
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
      await tester
          .pumpWidget(
            MaterialApp(
              home: LocalBackofficeScreen(
                database: database,
                printController: PosPrintController(FakePrinterTransport()),
                authorizedBy: const {'name': 'Premium Admin'},
                standalone: false,
                online: true,
                userRole: 'tenant_admin',
                storeName: 'Premium Store',
                onSaveWorkspaceSettings: (settings) async {
                  submittedSettings = settings;
                },
                onThemeChanged: (_) {},
                initialSection: LocalBackofficeSection.settings,
              ),
            ),
          )
          .timeout(const Duration(seconds: 15));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();

      await _scrollUntilBuilt(
        tester,
        find.text('Premium plan'),
      ).timeout(const Duration(seconds: 15));
      expect(find.text('Premium plan'), findsOneWidget);
      expect(find.text('Billing status: ACTIVE'), findsOneWidget);
      expect(find.text('Enabled modules: retail, cafe'), findsOneWidget);
      expect(
        find.text('Available modules: retail, cafe, restaurant'),
        findsOneWidget,
      );
      expect(find.text('License Key'), findsNothing);
      final tinField = find.widgetWithText(TextField, 'TIN (optional)');
      await _scrollUntilBuilt(tester, tinField);
      expect(tester.widget<TextField>(tinField).controller?.text, 'TIN-123456');
      final headerField = find.widgetWithText(
        TextField,
        'Receipt header line(s)',
      );
      await _scrollUntilBuilt(tester, headerField);
      expect(
        tester.widget<TextField>(headerField).controller?.text,
        'Thank you for shopping locally',
      );
      final saveButton = find.text('Save workspace settings');
      await _scrollUntilBuilt(tester, saveButton);
      await tester.tap(saveButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(submittedSettings?['receipt_tin'], 'TIN-123456');
      expect(
        submittedSettings?['receipt_header_note'],
        'Thank you for shopping locally',
      );
      expect(submittedSettings?['vat_registered'], isTrue);
      expect(submittedSettings?['vat_rate'], 10.5);
      expect(
        await tester.runAsync(() => database.appData('entitlements')),
        persistedEntitlements,
      );
    },
  );
}

Future<void> _scrollUntilBuilt(WidgetTester tester, Finder target) async {
  final list = find.byType(ListView).last;
  for (var index = 0; index < 30 && target.evaluate().isEmpty; index++) {
    await tester.drag(list, const Offset(0, -500));
    await tester.pump(const Duration(milliseconds: 100));
  }
}
