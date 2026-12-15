import 'package:ca_pos_mobile/core/accounting/accounting.dart' as accounting;
import 'package:ca_pos_mobile/core/network/mobile_api.dart';
import 'package:ca_pos_mobile/core/persistence/pos_database.dart';
import 'package:ca_pos_mobile/core/printing/pos_printer_transport.dart';
import 'package:ca_pos_mobile/features/pos/presentation/home_screen.dart';
import 'package:ca_pos_mobile/features/receipts/presentation/receipt_screen.dart';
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
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity'),
      (_) async => ['wifi'],
    );
    messenger.setMockStreamHandler(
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
  });

  test('refund serialization matches the mobile API contract', () {
    final refund = serializeMobileRefundPayload(
      id: 'refund-1',
      originalSaleId: 'sale-1',
      refundShiftId: 'shift-1',
      totalRefundCentavos: 2500,
      reason: 'Returned item',
      authorizedByUserId: 7,
      authorizedByRole: 'manager',
      items: [
        {
          'sale_item_id': 'sale-line-1',
          'product_id': 9,
          'variant_id': 3,
          'quantity': 1,
          'refund_amount_centavos': 2500,
          'stockDisposition': 'restock',
        },
      ],
      settlements: [
        {
          'id': 'settlement-1',
          'refund_method': 'CASH',
          'amount_centavos': 2500,
          'settlement_state': 'CONFIRMED',
        },
      ],
    );

    expect(refund['refund_items'], [
      {
        'sale_item_id': 'sale-line-1',
        'product_id': 9,
        'variant_id': 3,
        'quantity': 1,
        'refund_amount_centavos': 2500,
        'stock_disposition': 'RESTOCK',
      },
    ]);
    expect(refund.containsKey('items'), isFalse);
    expect(refund['settlements'], hasLength(1));
  });

  test('bank tender serializes with the backend payment method code', () {
    expect(
      accounting.paymentMethodApiCode(accounting.TenderMethod.bank),
      'bank_transfer',
    );
  });

  testWidgets('category color hydrates and styles filters and product cards', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    final database = await _createDatabase(
      categories: [
        {
          'id': 5,
          'name': 'Beverages',
          'slug': 'beverages',
          'sort_order': 0,
          'color': '#ef4444',
        },
      ],
      products: [
        {
          'id': 10,
          'category_id': 5,
          'name': 'Latte',
          'sku': 'LATTE',
          'selling_price': 25,
          'stock_qty': 0,
          'track_inventory': false,
          'active_batches': [
            {
              'batch_number': 'B-10',
              'expiry_date': DateTime.now()
                  .add(const Duration(days: 10))
                  .toIso8601String(),
              'qty_after': 2,
            },
          ],
        },
      ],
    );
    addTearDown(() async => tester.runAsync(database.close));

    final categoryColor = await tester.runAsync(
      () async => (await database.categories()).single['color'],
    );
    final storedColor = await tester.runAsync(
      () async => (await database.db.query(
        'categories',
        columns: ['color'],
      )).single['color'],
    );
    expect(categoryColor, '#ef4444');
    expect(storedColor, '#ef4444');

    await _pumpHome(tester, database);
    final filter = find.widgetWithText(ChoiceChip, 'Beverages');
    expect(
      tester.widget<ChoiceChip>(filter).selectedColor,
      const Color(0xFFEF4444),
    );
    await tester.tap(filter);
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(filter).selected, isTrue);
    expect(tester.widget<ChoiceChip>(filter).labelStyle?.color, Colors.black);

    final productCard = find
        .ancestor(of: find.text('Latte'), matching: find.byType(Card))
        .first;
    final shape =
        tester.widget<Card>(productCard).shape! as RoundedRectangleBorder;
    expect(shape.side.color, const Color(0xFFE2E8F0));
    expect(find.text('Expiring soon'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('variant picker is a centered dialog on desktop', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1440, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final database = await _createDatabase(
      products: [
        {
          'id': 10,
          'name': 'Americano',
          'sku': 'ESP-AMR-1-12',
          'selling_price': 0,
          'stock_qty': 0,
          'track_inventory': true,
          'has_variants': true,
          'variants': [
            {
              'id': 1,
              'name': 'Small 12oz',
              'sku': 'ESP-AMR-1-12',
              'selling_price': 89,
              'stock_qty': 5,
              'track_inventory': true,
              'is_active': true,
            },
            {
              'id': 2,
              'name': 'Medium 16oz',
              'sku': 'ESP-AMR-1-16',
              'selling_price': 79,
              'stock_qty': 4,
              'track_inventory': true,
              'is_active': true,
            },
          ],
        },
      ],
    );
    addTearDown(() async => tester.runAsync(database.close));

    await _pumpHome(tester, database);
    await tester.tap(find.text('Americano'));
    await tester.pumpAndSettle();

    expect(find.byType(Dialog), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('Choose an option'), findsOneWidget);
    expect(find.text('Small 12oz'), findsOneWidget);
    expect(find.text('Medium 16oz'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('variant initial stock persists with the product', () async {
    final database = await PosDatabase.open(databasePath: ':memory:');
    addTearDown(database.close);

    await database.saveProduct({
      'name': 'Americano',
      'selling_price': 79,
      'stock_qty': 0,
      'track_inventory': true,
      'variants': [
        {
          'name': 'Small 12oz',
          'selling_price': 89,
          'stock_qty': 5,
          'track_inventory': true,
          'is_active': true,
        },
      ],
    });

    final saved = (await database.products()).single;
    final variant = (saved['variants'] as List).single as Map;
    expect(variant['stock_qty'], 5.0);
    expect(variant['track_inventory'], isTrue);
  });

  testWidgets('item notes persist and modifiers can be added and removed', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    final database = await _createDatabase(
      products: [
        {
          'id': 10,
          'category_id': 5,
          'name': 'Latte',
          'selling_price': 25,
          'stock_qty': 0,
          'track_inventory': false,
          'modifiers': [
            {'id': 7, 'name': 'Oat milk', 'additional_price': 3},
          ],
        },
      ],
    );
    addTearDown(() async => tester.runAsync(database.close));
    await _pumpHome(tester, database);

    await tester.tap(find.text('Latte').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('View cart'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Item note'));
    await tester.pumpAndSettle();
    final noteField = find.byWidgetPredicate(
      (widget) =>
          widget is TextField &&
          widget.decoration?.labelText == 'Note for this item',
    );
    await tester.enterText(noteField, 'No sugar');
    await tester.tap(find.text('Save note'));
    await tester.pumpAndSettle();
    expect(find.text('Note: No sugar'), findsOneWidget);

    await tester.tap(find.byTooltip('Edit modifiers'));
    await tester.pumpAndSettle();
    var modifier = find.widgetWithText(CheckboxListTile, 'Oat milk');
    expect(tester.widget<CheckboxListTile>(modifier).value, isFalse);
    await tester.tap(modifier);
    await tester.tap(find.text('Save modifiers'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Edit modifiers'));
    await tester.pumpAndSettle();
    modifier = find.widgetWithText(CheckboxListTile, 'Oat milk');
    expect(tester.widget<CheckboxListTile>(modifier).value, isTrue);
    await tester.tap(modifier);
    await tester.tap(find.text('Save modifiers'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Continue to payment'));
    await tester.pumpAndSettle();
    final bankTransfer = find.widgetWithText(ChoiceChip, 'Bank Transfer');
    await tester.ensureVisible(bankTransfer);
    expect(bankTransfer, findsOneWidget);
    await tester.tap(find.text('Bank Transfer'));
    await tester.pumpAndSettle();
    final referenceField = find.byWidgetPredicate(
      (widget) =>
          widget is TextField &&
          widget.decoration?.labelText ==
              'Bank transfer reference number (optional)',
    );
    expect(referenceField, findsOneWidget);
  });

  test(
    'queued sales preserve item notes, modifiers, and split tenders',
    () async {
      final database = await PosDatabase.open(databasePath: ':memory:');
      addTearDown(database.close);
      await database.hydrate({
        'tenant': {},
        'entitlements': {},
        'receipt_settings': {},
        'store_settings': {},
        'categories': [],
        'products': [],
        'staff': [],
        'loyalty_customers': [],
        'loyalty_program': null,
        'business_day': null,
        'current_shift': {'uuid': 'shift-1', 'status': 'OPEN'},
      });
      final sale = {
        'client_sale_id': 'sale-with-item-details',
        'shift_uuid': 'shift-1',
        'grand_total': 28,
        'sale_items': [
          {
            'uuid': 'sale-line-1',
            'product_id': 10,
            'product_name': 'Latte',
            'quantity': 1,
            'unit_price': 28,
            'line_total': 28,
            'item_note': 'No sugar',
            'modifiers_json': [
              {'id': 7, 'name': 'Oat milk', 'additional_price': 3},
            ],
          },
        ],
        'payments': [
          {'uuid': 'payment-1', 'method': 'bank_transfer', 'amount': 10},
          {'uuid': 'payment-2', 'method': 'cash', 'amount': 18},
        ],
      };
      await database.enqueueSale(
        clientSaleId: 'sale-with-item-details',
        shiftId: 'shift-1',
        sale: sale,
      );

      final queuedSale = (await database.pendingSales()).single;
      final line = (queuedSale['sale_items'] as List).single as Map;
      expect(line['item_note'], 'No sugar');
      expect((line['modifiers_json'] as List).single['name'], 'Oat milk');
      expect(
        (queuedSale['payments'] as List)
            .map((payment) => (payment as Map)['method'])
            .toList(),
        ['bank_transfer', 'cash'],
      );
    },
  );

  testWidgets(
    'offline Cloud receipt makes the refund connection requirement clear',
    (tester) async {
      late PosDatabase database;
      await tester.runAsync(() async {
        database = await PosDatabase.open(databasePath: ':memory:');
      });
      addTearDown(() async => tester.runAsync(database.close));
      final sale = {
        'shift_uuid': 'shift-1',
        'status': 'completed',
        'subtotal': 10,
        'grand_total': 10,
        'sale_items': [
          {
            'uuid': 'sale-line-1',
            'product_name': 'Latte',
            'quantity': 1,
            'unit_price': 10,
            'line_total': 10,
          },
        ],
        'payments': [
          {'uuid': 'payment-1', 'method': 'cash', 'amount': 10},
        ],
      };

      await tester.pumpWidget(
        MaterialApp(
          home: ReceiptScreen(
            receipt: {'sale': sale},
            settings: const {},
            database: database,
            storeSettings: const {},
            printerSettings: const {
              'printer_enabled': false,
              'printer_transport': 'FAKE',
              'printer_target': 'test-printer',
            },
            printController: PosPrintController(FakePrinterTransport()),
            cloudMode: true,
            onlineActionsAvailable: () => false,
            onVoidSale: (_, _, _) async => null,
            onRefundSale: (_, _, _) async => null,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Order #Pending'), findsOneWidget);
      expect(
        find.text(
          'Refunds require an active internet connection and are not queued for offline sync.',
        ),
        findsOneWidget,
      );
    },
  );
}

Future<PosDatabase> _createDatabase({
  List<Map<String, dynamic>> categories = const [],
  required List<Map<String, dynamic>> products,
}) async {
  late PosDatabase database;
  await TestWidgetsFlutterBinding.ensureInitialized().runAsync(() async {
    database = await PosDatabase.open(databasePath: ':memory:');
    final profile = {'store_uuid': 'local-store', 'store_name': 'Test Store'};
    await database.saveLocalStoreProfile(profile);
    await database.hydrate({
      'tenant': {'id': 1, 'name': 'Test Store', 'store_archetype': 'cafe'},
      'entitlements': {
        'enabled_modules': ['retail', 'cafe'],
      },
      'receipt_settings': {'store_name': 'Test Store'},
      'store_settings': {
        'allow_negative_stock': true,
        'require_pin_for_line_void': false,
        'vat_registered': false,
        'vat_rate': 12,
        'payment_config': {
          'cash': {'enabled': true},
          'gcash': {'enabled': true},
          'maya': {'enabled': true},
          'bank_transfer': {'enabled': true},
        },
      },
      'categories': categories,
      'products': products,
      'staff': [],
      'loyalty_program': null,
      'loyalty_customers': [],
      'business_day': {
        'uuid': 'business-day-1',
        'business_date': '2026-12-14',
        'status': 'OPEN',
      },
      'current_shift': {
        'uuid': 'shift-1',
        'cashier_id': 1,
        'cashier_name': 'Test Owner',
        'cashier_role': 'owner',
        'status': 'OPEN',
        'opening_cash': 0,
      },
    }, localProfile: profile);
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
