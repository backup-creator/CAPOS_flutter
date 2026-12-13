import 'dart:io';

import 'package:ca_pos_mobile/core/persistence/pos_database.dart';
import 'package:ca_pos_mobile/core/utils/sale_math.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Phase 1 sale tax snapshots', () {
    test(
      'calculates VAT-inclusive standard sales and Senior/PWD exemption',
      () {
        final standard = calculateSaleTaxBreakdown(
          lines: const [SaleTaxLine(amount: 112, taxCategory: 'standard')],
          vatRegistered: true,
          vatRate: 12,
        );
        expect(standard.taxableSalesTotal, 100);
        expect(standard.vatAmount, 12);
        expect(standard.grandTotal, 112);

        final senior = calculateSaleTaxBreakdown(
          lines: const [SaleTaxLine(amount: 112, taxCategory: 'standard')],
          vatRegistered: true,
          vatRate: 12,
          seniorPwd: true,
        );
        expect(senior.seniorPwdDiscountAmount, 20);
        expect(senior.taxableSalesTotal, 0);
        expect(senior.vatAmount, 0);
        expect(senior.vatExemptSalesTotal, 80);
        expect(senior.grandTotal, 80);
      },
    );

    test('applies Senior/PWD discount with no VAT for non-VAT stores', () {
      final result = calculateSaleTaxBreakdown(
        lines: const [SaleTaxLine(amount: 100, taxCategory: 'standard')],
        vatRegistered: false,
        vatRate: 12,
        seniorPwd: true,
      );
      expect(result.vatAmount, 0);
      expect(result.seniorPwdDiscountAmount, 20);
      expect(result.grandTotal, 80);
      expect(result.isVatRegistered, isFalse);
    });

    test('separates exempt and zero-rated lines from standard VAT', () {
      final result = calculateSaleTaxBreakdown(
        lines: const [
          SaleTaxLine(amount: 112, taxCategory: 'standard'),
          SaleTaxLine(amount: 50, taxCategory: 'exempt'),
          SaleTaxLine(amount: 20, taxCategory: 'zero_rated'),
        ],
        vatRegistered: true,
        vatRate: 12,
      );
      expect(result.taxableSalesTotal, 100);
      expect(result.vatAmount, 12);
      expect(result.vatExemptSalesTotal, 50);
      expect(result.zeroRatedSalesTotal, 20);
      expect(result.grandTotal, 182);
    });
  });

  group('Phase 1 SQLite operations', () {
    test('Cloud low_stock_threshold hydrates into the reorder level', () async {
      final database = await _newDatabase();
      await database.hydrate({
        'tenant': {'name': 'Cloud Store'},
        'entitlements': {},
        'receipt_settings': {},
        'store_settings': {'store_name': 'Cloud Store'},
        'categories': [],
        'products': [
          {
            'id': 42,
            'name': 'Low Stock Cloud Item',
            'stock_qty': 3,
            'selling_price': 20,
            'track_inventory': true,
            'is_active': true,
            'low_stock_threshold': 5,
          },
        ],
        'staff': [],
        'loyalty_program': null,
        'loyalty_customers': [],
        'business_day': null,
        'current_shift': null,
      });

      expect((await database.productById(42))?['reorder_level'], 5.0);
      expect((await database.lowStockProducts()).map((item) => item['name']), [
        'Low Stock Cloud Item',
      ]);
    });

    test('upgrades v4 without losing receipts or queued sales', () async {
      final directory = await Directory.systemTemp.createTemp(
        'ca_pos_v4_migration_',
      );
      addTearDown(() => directory.delete(recursive: true));
      final databasePath = path.join(directory.path, 'migration.db');
      final oldDatabase = await databaseFactory.openDatabase(
        databasePath,
        options: OpenDatabaseOptions(
          version: 4,
          onCreate: (db, _) async {
            await db.execute('''
              CREATE TABLE receipts (
                client_sale_id TEXT PRIMARY KEY,
                receipt_json TEXT NOT NULL,
                created_at TEXT NOT NULL,
                synced INTEGER NOT NULL DEFAULT 0
              )
            ''');
            await db.execute('''
              CREATE TABLE offline_sales_queue (
                client_sale_id TEXT PRIMARY KEY,
                sale_json TEXT NOT NULL,
                created_at TEXT NOT NULL,
                status TEXT NOT NULL DEFAULT 'pending',
                error TEXT
              )
            ''');
            await db.insert('receipts', {
              'client_sale_id': 'kept-sale',
              'receipt_json': '{"receipt_no":"SI-000001"}',
              'created_at': '2025-01-01T10:00:00Z',
            });
            await db.insert('offline_sales_queue', {
              'client_sale_id': 'kept-sale',
              'sale_json': '{"client_sale_id":"kept-sale"}',
              'created_at': '2025-01-01T10:00:00Z',
            });
          },
        ),
      );
      await oldDatabase.close();

      final database = await PosDatabase.open(databasePath: databasePath);
      addTearDown(database.db.close);
      expect((await database.receipts()).single['receipt_no'], 'SI-000001');
      expect(
        (await database.pendingSales()).single['client_sale_id'],
        'kept-sale',
      );
      final receiptColumns = (await database.db.rawQuery(
        'PRAGMA table_info(receipts)',
      )).map((row) => row['name']);
      final queueColumns = (await database.db.rawQuery(
        'PRAGMA table_info(offline_sales_queue)',
      )).map((row) => row['name']);
      expect(
        receiptColumns,
        containsAll(['reprint_count', 'last_reprinted_at']),
      );
      expect(
        queueColumns,
        containsAll(['operation', 'server_synced_before_void']),
      );
    });

    test(
      'stock guard rejects oversell atomically and allows it when configured',
      () async {
        final database = await _newDatabase();
        await _seedCatalog(database, stock: 2);
        await _openShift(database);

        await expectLater(
          database.enqueueSale(
            clientSaleId: 'blocked-sale',
            shiftId: 'test-shift',
            sale: _sale(quantity: 3),
            inventoryQuantities: {1: 3},
            allowNegativeStock: false,
          ),
          throwsA(isA<StateError>()),
        );
        expect((await database.productById(1))!['stock_qty'], 2);
        expect(await database.pendingCount(), 0);

        await database.enqueueSale(
          clientSaleId: 'oversell-sale',
          shiftId: 'test-shift',
          sale: _sale(quantity: 3),
          inventoryQuantities: {1: 3},
          allowNegativeStock: true,
        );
        expect((await database.productById(1))!['stock_qty'], '-1.00');
      },
    );

    test('void restores inventory, retains variant payload, and never reuses receipt numbers', () async {
      final database = await _newDatabase();
      await _seedCatalog(database, stock: 5);
      await _openShift(database);
      final firstNumbers = await database.allocateReceiptNumbers(
        businessDayId: 'day-1',
        businessDate: '2025-01-01',
      );
      expect(firstNumbers.receiptNumber, 'SI-000001');
      expect(firstNumbers.dailyOrderNumber, 1);
      final sale = _sale(quantity: 2)
        ..['client_sale_id'] = 'voided-sale'
        ..['order_number'] = firstNumbers.receiptNumber;
      final receipt = {
        'client_sale_id': 'voided-sale',
        'receipt_no': firstNumbers.receiptNumber,
        'daily_order_no': firstNumbers.dailyOrderNumber,
        'business_day_id': 'day-1',
        'sale': sale,
      };
      await database.enqueueSale(
        clientSaleId: 'voided-sale',
        shiftId: 'test-shift',
        sale: sale,
        receipt: receipt,
        inventoryQuantities: {1: 2},
        allowNegativeStock: false,
      );
      expect((await database.productById(1))!['stock_qty'], '3.00');

      final updated = await database.voidReceipt(
        clientSaleId: 'voided-sale',
        reason: 'Customer cancellation',
        manager: {'id': 5, 'name': 'Manager', 'role': 'owner'},
      );
      expect(updated['void_reason'], 'Customer cancellation');
      expect(updated['inventory_restored'], isTrue);
      expect((await database.productById(1))!['stock_qty'], '5.00');
      final queuedVoid = (await database.pendingSales()).single;
      expect(queuedVoid['status'], 'voided');
      expect(queuedVoid['manager_pin'], isNull);
      expect(
        (queuedVoid['sale_items'] as List).single['product_variant_id'],
        8,
      );
      expect(
        (queuedVoid['sale_items'] as List).single['variant_name'],
        'Large',
      );

      expect(await database.recordReceiptReprint('voided-sale'), 1);
      expect(await database.recordReceiptReprint('voided-sale'), 2);
      final savedReceipt = await database.receiptById('voided-sale');
      expect(savedReceipt!['reprint_count'], 2);
      expect(savedReceipt['last_reprinted_at'], isA<String>());

      final nextNumbers = await database.allocateReceiptNumbers(
        businessDayId: 'day-1',
        businessDate: '2025-01-01',
      );
      expect(nextNumbers.receiptNumber, 'SI-000002');
      expect(nextNumbers.dailyOrderNumber, 2);
    });

    test(
      'persists cart-void audit rows for the requested business day and shift',
      () async {
        final database = await _newDatabase();
        await database.insertCartVoidLogs([
          {
            'uuid': 'void-log-1',
            'business_day_id': 'day-1',
            'shift_uuid': 'shift-1',
            'product_id': 1,
            'product_name': 'Coffee',
            'variant_name': 'Large',
            'qty_removed': 1,
            'unit_price': 20,
            'line_value': 20,
            'authorized_by_user_id': 5,
            'authorized_by_name': 'Manager',
            'reason': 'Line removed',
            'created_at': '2025-01-01T10:00:00Z',
          },
        ]);

        final rows = await database.cartVoidLogs(
          businessDayId: 'day-1',
          shiftUuid: 'shift-1',
        );
        expect(rows, hasLength(1));
        expect(rows.single['line_value'], 20);
        expect(await database.cartVoidLogs(shiftUuid: 'other-shift'), isEmpty);
      },
    );

    test('closes the local day while persisting its Z-Reading and cumulative total', () async {
      final database = await _newDatabase();
      await database.setSingleton('business_day', {'uuid': 'day-1'});
      await database.setSingleton('current_shift', {'uuid': 'shift-1'});

      await database.closeLocalBusinessDay(
        reading: {'business_date': '2025-01-01', 'net_sales': 42},
        cumulativeGrandTotal: 142,
      );

      expect(await database.singleton('business_day'), isNull);
      expect(await database.singleton('current_shift'), isNull);
      expect((await database.appData('latest_z_reading'))!['net_sales'], 42);
      expect((await database.appData('cumulative_grand_total'))!['value'], 142);
    });
  });
}

Future<PosDatabase> _newDatabase() async {
  final database = await PosDatabase.open(databasePath: inMemoryDatabasePath);
  addTearDown(database.db.close);
  return database;
}

Future<void> _openShift(PosDatabase database) =>
    database.setSingleton('current_shift', {
      'uuid': 'test-shift',
      'status': 'open',
      'opening_cash': 0,
      'cashier_id': 5,
      'cashier_role': 'owner',
    });

Future<void> _seedCatalog(PosDatabase database, {required double stock}) async {
  await database.hydrate({
    'tenant': {},
    'entitlements': {},
    'receipt_settings': {},
    'store_settings': {
      'allow_negative_stock': true,
      'require_pin_for_line_void': false,
      'vat_registered': false,
      'vat_rate': 12,
    },
    'categories': [],
    'products': [
      {
        'id': 1,
        'name': 'Coffee',
        'stock_qty': stock,
        'selling_price': 20,
        'cost_price': 8,
        'track_inventory': true,
        'variants': [
          {
            'id': 8,
            'name': 'Large',
            'sku': 'COF-L',
            'barcode': '888',
            'cost_price': 10,
            'selling_price': 25,
            'is_active': true,
          },
        ],
      },
    ],
    'staff': [],
    'loyalty_program': null,
    'loyalty_customers': [],
    'business_day': null,
    'current_shift': null,
  });
}

Map<String, dynamic> _sale({required double quantity}) => {
  'status': 'completed',
  'subtotal': quantity * 25,
  'grand_total': quantity * 25,
  'sale_items': [
    {
      'product_id': 1,
      'product_variant_id': 8,
      'variant_name': 'Large',
      'quantity': quantity,
      'unit_price': 25,
    },
  ],
};
