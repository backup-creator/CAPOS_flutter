import 'dart:convert';
import 'dart:io';

import 'package:ca_pos_mobile/core/persistence/pos_database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test(
    'delivery parked order round-trips order type and clears dine-in table',
    () async {
      final database = await PosDatabase.open(databasePath: ':memory:');
      addTearDown(database.close);
      await database.parkOrder(
        id: 'delivery-1',
        label: 'Delivery order',
        cartPayload: {
          'order_type': 'delivery',
          'table_label': null,
          'cart': [],
        },
        itemCount: 1,
        subtotalCentavos: 0,
      );

      final parked = await database.parkedOrderById('delivery-1');
      expect(parked, isNotNull);
      final payload = jsonDecode(parked!['cart_payload_json'] as String);
      expect(payload['order_type'], 'delivery');
      expect(payload['table_label'], isNull);
    },
  );

  test('Standalone business day reopen requires reason and persists audit metadata', () async {
    final database = await PosDatabase.open(databasePath: ':memory:');
    addTearDown(database.close);
    await database.closeLocalBusinessDay(
      reading: {'business_date': '2026-12-15', 'z_reading_number': 7},
      cumulativeGrandTotal: 1000,
    );

    expect(
      () => database.reopenLocalBusinessDay(
        reason: 'fix',
        reopenedBy: const {'id': 1, 'name': 'Owner', 'role': 'owner'},
      ),
      throwsArgumentError,
    );

    final reopened = await database.reopenLocalBusinessDay(
      reason: 'Correction after Z-reading',
      reopenedBy: const {'id': 1, 'name': 'Owner', 'role': 'owner'},
    );
    expect(reopened['status'], 'open');
    expect(reopened['reopen_reason'], 'Correction after Z-reading');
    expect(reopened['reopened_by']['role'], 'owner');
    expect((await database.singleton('business_day'))?['status'], 'open');
  });

  test(
    'v10 to v11 migration preserves rows and permits open-price refunds',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'ca_pos_v10_park_',
      );
      addTearDown(() => directory.delete(recursive: true));
      final databasePath = path.join(directory.path, 'legacy.db');
      final legacy = await databaseFactory.openDatabase(
        databasePath,
        options: OpenDatabaseOptions(
          version: 10,
          onCreate: (db, _) async {
            await db.execute('''
            CREATE TABLE shifts (
              shift_id TEXT PRIMARY KEY,
              status TEXT NOT NULL
            )
          ''');
            await db.execute('''
            CREATE TABLE drawer_movements (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              event_key TEXT NOT NULL UNIQUE,
              shift_id TEXT NOT NULL,
              movement_type TEXT NOT NULL,
              amount_centavos INTEGER NOT NULL,
              source_type TEXT NOT NULL,
              source_id TEXT NOT NULL,
              created_at TEXT NOT NULL
            )
          ''');
            await db.execute('''
            CREATE TABLE sale_refunds (
              id TEXT PRIMARY KEY,
              original_sale_id TEXT NOT NULL,
              refund_shift_id TEXT NOT NULL,
              total_refund_centavos INTEGER NOT NULL,
              reason TEXT NOT NULL,
              authorized_by_user_id TEXT NOT NULL,
              authorized_by_role TEXT NOT NULL,
              created_at TEXT NOT NULL
            )
          ''');
            await db.execute('''
            CREATE TABLE sale_items (
              id TEXT PRIMARY KEY,
              sale_id TEXT NOT NULL,
              line_index INTEGER NOT NULL,
              product_id TEXT,
              variant_id TEXT,
              gross_centavos INTEGER NOT NULL,
              line_discount_centavos INTEGER NOT NULL DEFAULT 0,
              allocated_cart_discount_centavos INTEGER NOT NULL DEFAULT 0,
              sc_pwd_discount_centavos INTEGER NOT NULL DEFAULT 0,
              vat_exempt_centavos INTEGER NOT NULL DEFAULT 0,
              vat_amount_centavos INTEGER NOT NULL DEFAULT 0,
              net_centavos INTEGER NOT NULL,
              is_sc_pwd_eligible INTEGER NOT NULL DEFAULT 0,
              json TEXT NOT NULL,
              UNIQUE(sale_id, line_index)
            )
          ''');
            await db.execute('''
            CREATE TABLE sale_refund_items (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              refund_id TEXT NOT NULL REFERENCES sale_refunds(id),
              sale_item_id TEXT NOT NULL,
              product_id TEXT NOT NULL,
              variant_id TEXT,
              quantity REAL NOT NULL,
              refund_amount_centavos INTEGER NOT NULL,
              stock_disposition TEXT NOT NULL
            )
          ''');
            await db.insert('shifts', {
              'shift_id': 'shift-v10',
              'status': 'OPEN',
            });
            await db.insert('drawer_movements', {
              'event_key': 'existing-event',
              'shift_id': 'shift-v10',
              'movement_type': 'SALE_CASH_IN',
              'amount_centavos': 3000,
              'source_type': 'SALE',
              'source_id': 'existing-sale',
              'created_at': '2026-12-10T10:00:00Z',
            });
            await db.insert('sale_items', {
              'id': 'existing-line',
              'sale_id': 'existing-sale',
              'line_index': 0,
              'product_id': '42',
              'gross_centavos': 3000,
              'net_centavos': 3000,
              'json': jsonEncode({'name': 'Existing item'}),
            });
          },
        ),
      );
      await legacy.close();

      final database = await PosDatabase.open(databasePath: databasePath);
      addTearDown(database.close);
      expect(await database.db.getVersion(), 17);
      expect(await database.db.query('parked_orders'), isEmpty);
      expect(
        (await database.db.query('sale_items')).single['id'],
        'existing-line',
      );
      expect(
        (await database.drawerMovements('shift-v10')).single['event_key'],
        'existing-event',
      );
      final refundInfo = await database.db.rawQuery(
        'PRAGMA table_info(sale_refund_items)',
      );
      final productColumn = refundInfo.singleWhere(
        (row) => row['name'] == 'product_id',
      );
      expect(productColumn['notnull'], 0);
      expect(refundInfo.map((row) => row['name']), contains('is_open_price'));
      await database.db.insert('sale_refund_items', {
        'refund_id': 'open-refund',
        'sale_item_id': 'open-line',
        'product_id': null,
        'quantity': 1,
        'refund_amount_centavos': 5000,
        'stock_disposition': 'RESTOCK',
        'is_open_price': 1,
      });
      expect(
        (await database.db.query('sale_refund_items')).single['is_open_price'],
        1,
      );
    },
  );

  test(
    'parking and discarding orders has no sales, stock, or ledger effects',
    () async {
      final database = await _newDatabase();
      addTearDown(database.close);
      await _openShift(database, 'park-shift');
      await _insertTrackedProduct(database, stock: 10);
      final beforeMovements = await database.drawerMovements('park-shift');

      await database.parkOrder(
        id: 'parked-1',
        label: 'Table 3',
        note: 'No onions',
        cartPayload: {
          'version': 1,
          'lines': [
            {
              'product': {'id': 8, 'selling_price_centavos': 10000},
              'unit_price_centavos': 10000,
              'quantity': 1,
            },
            {
              'is_open_price': true,
              'product': {'name': 'Tingi', 'selling_price_centavos': 3550},
              'unit_price_centavos': 3550,
              'quantity': 2,
            },
          ],
        },
        itemCount: 2,
        subtotalCentavos: 17100,
        createdByUserId: 'cashier-1',
        createdByRole: 'Cashier',
      );
      expect(await database.parkedOrders(), hasLength(1));
      expect((await database.db.query('products')).single['stock_qty'], 10);
      expect(await database.db.query('receipts'), isEmpty);
      expect(await database.db.query('offline_sales_queue'), isEmpty);
      expect(await database.db.query('sale_payments'), isEmpty);
      expect(await database.drawerMovements('park-shift'), beforeMovements);

      expect(await database.discardParkedOrder('parked-1'), isTrue);
      expect(await database.parkedOrders(), isEmpty);
      expect((await database.db.query('products')).single['stock_qty'], 10);
      expect(await database.drawerMovements('park-shift'), beforeMovements);
    },
  );

  test('resuming a parked cart removes only its parked row', () async {
    final database = await _newDatabase();
    addTearDown(database.close);
    await database.parkOrder(
      id: 'resume-me',
      label: 'Walk-in',
      cartPayload: {
        'lines': [
          {'uuid': 'open-1', 'is_open_price': true},
        ],
        'cart_state': {'senior_pwd': true, 'sc_pwd_id': 'SC-01'},
      },
      itemCount: 1,
      subtotalCentavos: 3550,
    );
    final resumed = await database.resumeParkedOrder('resume-me');
    expect(resumed?['label'], 'Walk-in');
    expect(
      (resumed?['cart_payload'] as Map)['cart_state']['sc_pwd_id'],
      'SC-01',
    );
    expect(await database.parkedOrders(), isEmpty);
  });

  test(
    'open-price sale supports same-shift void and closed-shift refunds',
    () async {
      final database = await _newDatabase();
      addTearDown(database.close);
      await _insertTrackedProduct(database, stock: 10);
      await _openShift(database, 'void-shift');
      await database.enqueueSale(
        clientSaleId: 'void-open-sale',
        shiftId: 'void-shift',
        sale: _sale(
          id: 'void-open-sale',
          items: [
            _openItem('void-open-line', 50),
            _catalogItem('void-catalog-line', 8, 100),
          ],
          payments: [_cashPayment('void-cash', 15000)],
        ),
        inventoryQuantities: {8: 1},
      );
      expect((await database.db.query('products')).single['stock_qty'], 9);
      final savedItems = await database.db.query(
        'sale_items',
        where: 'sale_id = ?',
        whereArgs: ['void-open-sale'],
        orderBy: 'line_index',
      );
      expect(savedItems.first['product_id'], isNull);
      expect(savedItems.first['is_open_price'], 1);
      await database.voidReceipt(
        clientSaleId: 'void-open-sale',
        reason: 'Duplicate',
        manager: {'id': 'manager-1', 'role': 'Manager'},
      );
      expect((await database.db.query('products')).single['stock_qty'], 10);
      expect(await database.drawerBalanceCentavos('void-shift'), 0);

      await database.enqueueSale(
        clientSaleId: 'refund-open-sale',
        shiftId: 'void-shift',
        sale: _sale(
          id: 'refund-open-sale',
          items: [
            _openItem('refund-open-line', 50),
            _catalogItem('refund-catalog-line', 8, 100),
          ],
          payments: [_cashPayment('refund-cash', 15000)],
        ),
        inventoryQuantities: {8: 1},
      );
      await database.closeShift(
        shiftId: 'void-shift',
        countedCashCents: 15000,
        closedByUserId: 'manager-1',
        closedByRole: 'Manager',
      );
      await _openShift(database, 'refund-shift');

      for (final (index, amount) in [(0, 2500), (1, 2500)]) {
        final refundId = 'open-refund-$index';
        await database.createSaleRefund(
          refundId: refundId,
          originalSaleId: 'refund-open-sale',
          refundShiftId: 'refund-shift',
          reason: 'Open-price item return',
          authorizedBy: {'id': 'manager-1', 'role': 'Manager'},
          items: [
            {
              'saleItemId': 'refund-open-line',
              'quantity': .5,
              'refundAmountCentavos': amount,
              'stockDisposition': 'RESTOCK',
            },
          ],
          settlements: [
            {
              'id': 'settlement-$index',
              'method': 'CASH',
              'amountCentavos': amount,
              'state': 'CONFIRMED',
            },
          ],
        );
      }
      expect((await database.db.query('products')).single['stock_qty'], 9);
      final refundItems = await database.db.query(
        'sale_refund_items',
        where: "sale_item_id = ?",
        whereArgs: ['refund-open-line'],
      );
      expect(refundItems, hasLength(2));
      expect(refundItems.every((row) => row['product_id'] == null), isTrue);
      expect(refundItems.every((row) => row['is_open_price'] == 1), isTrue);
    },
  );
}

Future<PosDatabase> _newDatabase() =>
    PosDatabase.open(databasePath: inMemoryDatabasePath);

Future<void> _openShift(PosDatabase database, String shiftId) =>
    database.setSingleton('current_shift', {
      'uuid': shiftId,
      'status': 'open',
      'opening_cash': 0,
      'opened_at': DateTime.utc(2026, 12, 10).toIso8601String(),
    });

Future<void> _insertTrackedProduct(
  PosDatabase database, {
  required double stock,
}) async {
  final product = {
    'id': 8,
    'name': 'Tracked product',
    'track_inventory': true,
    'stock_qty': stock.toStringAsFixed(2),
    'selling_price': 100.0,
    'variants': <Map<String, dynamic>>[],
  };
  await database.db.insert('products', {
    'id': 8,
    'name': 'Tracked product',
    'sku': null,
    'barcode': null,
    'stock_qty': stock,
    'selling_price': 100,
    'json': jsonEncode(product),
  });
}

Map<String, dynamic> _sale({
  required String id,
  required List<Map<String, dynamic>> items,
  required List<Map<String, dynamic>> payments,
}) => {
  'client_sale_id': id,
  'status': 'completed',
  'grand_total': 150.0,
  'subtotal': 150.0,
  'sale_items': items,
  'payments': payments,
};

Map<String, dynamic> _openItem(String id, double amount) => {
  'uuid': id,
  'product_id': null,
  'is_open_price': true,
  'product_name': 'Open price',
  'quantity': 1.0,
  'line_total': amount,
  'gross_centavos': (amount * 100).round(),
};

Map<String, dynamic> _catalogItem(String id, int productId, double amount) => {
  'uuid': id,
  'product_id': productId,
  'is_open_price': false,
  'product_name': 'Tracked product',
  'quantity': 1.0,
  'line_total': amount,
  'gross_centavos': (amount * 100).round(),
};

Map<String, dynamic> _cashPayment(String id, int amountCentavos) => {
  'payment_id': id,
  'uuid': id,
  'method': 'cash',
  'amount': amountCentavos / 100,
  'amount_tendered': amountCentavos / 100,
  'change_amount': 0,
  'tendered_centavos': amountCentavos,
  'applied_centavos': amountCentavos,
  'change_centavos': 0,
};
