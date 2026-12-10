import 'dart:convert';
import 'dart:io';

import 'package:ca_pos_mobile/core/accounting/accounting.dart' as accounting;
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
    'v9 migration preserves sales and backfills normalized tender legs',
    () async {
      final directory = await Directory.systemTemp.createTemp('ca_pos_v9_tax_');
      addTearDown(() => directory.delete(recursive: true));
      final databasePath = path.join(directory.path, 'legacy.db');
      final legacy = await databaseFactory.openDatabase(
        databasePath,
        options: OpenDatabaseOptions(
          version: 9,
          onCreate: (db, _) async {
            await db.execute('''
            CREATE TABLE shifts (
              shift_id TEXT PRIMARY KEY,
              status TEXT NOT NULL
            )
          ''');
            await db.execute('''
            CREATE TABLE store_settings (
              id INTEGER PRIMARY KEY,
              json TEXT NOT NULL
            )
          ''');
            await db.execute('''
            CREATE TABLE receipts (
              client_sale_id TEXT PRIMARY KEY,
              receipt_json TEXT NOT NULL,
              created_at TEXT NOT NULL,
              synced INTEGER NOT NULL DEFAULT 0,
              shift_id TEXT
            )
          ''');
            await db.execute('''
            CREATE TABLE offline_sales_queue (
              client_sale_id TEXT PRIMARY KEY,
              sale_json TEXT NOT NULL,
              created_at TEXT NOT NULL,
              status TEXT NOT NULL DEFAULT 'pending',
              error TEXT,
              shift_id TEXT
            )
          ''');
            await db.insert('shifts', {
              'shift_id': 'legacy-shift',
              'status': 'OPEN',
            });
            await db.insert('store_settings', {
              'id': 1,
              'json': jsonEncode({'vat_registered': true}),
            });
            final sale = {
              'client_sale_id': 'legacy-sale',
              'status': 'completed',
              'grand_total': 10.0,
              'subtotal': 10.0,
              'payment_method': 'cash',
              'amount_tendered': 10.0,
              'change_amount': 0.0,
              'sale_items': [
                {'uuid': 'legacy-item', 'product_id': 3, 'line_total': 10.0},
              ],
            };
            await db.insert('receipts', {
              'client_sale_id': 'legacy-sale',
              'receipt_json': jsonEncode({'sale': sale}),
              'created_at': '2026-01-01T10:00:00Z',
              'shift_id': 'legacy-shift',
            });
          },
        ),
      );
      await legacy.close();

      final database = await PosDatabase.open(databasePath: databasePath);
      addTearDown(database.close);
      expect(await database.db.getVersion(), 15);
      expect((await database.storeSettings())!['tax_regime'], 'VAT_REGISTERED');
      expect(
        await database.db.query(
          'receipts',
          where: 'client_sale_id = ?',
          whereArgs: ['legacy-sale'],
        ),
        hasLength(1),
      );
      final payments = await database.db.query(
        'sale_payments',
        where: 'sale_id = ?',
        whereArgs: ['legacy-sale'],
      );
      expect(payments, hasLength(1));
      expect(payments.single['id'], 'legacy:legacy-sale:0');
      expect(payments.single['applied_centavos'], 1000);
      final items = await database.db.query(
        'sale_items',
        where: 'sale_id = ?',
        whereArgs: ['legacy-sale'],
      );
      expect(items, hasLength(1));
      expect(items.single['gross_centavos'], 1000);
    },
  );

  test(
    'split cash and GCash tender persist separately and reverse cash once',
    () async {
      final database = await _newDatabase();
      addTearDown(database.close);
      await _openShift(database, 'split-shift');
      await database.enqueueSale(
        clientSaleId: 'split-sale',
        shiftId: 'split-shift',
        sale: _sale(
          id: 'split-sale',
          total: 8.5,
          items: [_item('split-line', gross: 8.5)],
          payments: [
            _payment(
              id: 'gcash-leg',
              method: 'gcash',
              tendered: 500,
              applied: 500,
            ),
            _payment(
              id: 'cash-leg',
              method: 'cash',
              tendered: 400,
              applied: 350,
              change: 50,
            ),
          ],
        ),
      );

      final payments = await database.db.query(
        'sale_payments',
        where: 'sale_id = ?',
        whereArgs: ['split-sale'],
        orderBy: 'id',
      );
      expect(payments.map((row) => row['tender_method']), ['CASH', 'GCASH']);
      expect(payments.map((row) => row['applied_centavos']), [350, 500]);
      expect(await database.drawerBalanceCentavos('split-shift'), 350);
      expect(
        (await database.drawerMovements('split-shift'))
            .where((row) => row['movement_type'] == 'SALE_CASH_IN'),
        hasLength(1),
      );

      await database.voidReceipt(
        clientSaleId: 'split-sale',
        reason: 'Duplicate',
        manager: {'id': 'manager-1', 'role': 'Manager'},
      );
      expect(await database.drawerBalanceCentavos('split-shift'), 0);
      expect(
        (await database.drawerMovements('split-shift'))
            .where((row) => row['movement_type'] == 'VOID_CASH_OUT'),
        hasLength(1),
      );
      final receipt = await database.receiptById('split-sale');
      expect((receipt!['sale'] as Map)['status'], 'voided');
    },
  );

  test(
    'tax breakdown and largest remainder allocations persist by line order',
    () async {
      final vat = accounting.calculateScPwd(
        regime: accounting.TaxRegime.vatRegistered,
        lines: const [
          accounting.TaxLine(
            lineIndex: 0,
            grossCents: 11200,
            scPwdEligible: true,
          ),
          accounting.TaxLine(
            lineIndex: 1,
            grossCents: 5600,
            scPwdEligible: false,
          ),
        ],
      );
      expect(vat.totalCents, 13600);
      expect(vat.vatCents, 600);
      expect(vat.vatExemptSalesCents, 8000);

      for (final regime in [
        accounting.TaxRegime.nonVat,
        accounting.TaxRegime.percentageTax,
      ]) {
        final result = accounting.calculateScPwd(
          regime: regime,
          lines: const [
            accounting.TaxLine(
              lineIndex: 0,
              grossCents: 10000,
              scPwdEligible: true,
            ),
            accounting.TaxLine(
              lineIndex: 1,
              grossCents: 5000,
              scPwdEligible: false,
            ),
          ],
        );
        expect(result.totalCents, 13000);
        expect(result.vatCents, 0);
        expect(
          result.accountantReviewRequired,
          regime == accounting.TaxRegime.percentageTax,
        );
      }

      final allocations = accounting.allocateDiscountLargestRemainder(
        discountCents: 1000,
        lines: const [
          accounting.DiscountLine(lineIndex: 0, amountCents: 10000),
          accounting.DiscountLine(lineIndex: 1, amountCents: 10000),
          accounting.DiscountLine(lineIndex: 2, amountCents: 10000),
        ],
      );
      final database = await _newDatabase();
      addTearDown(database.close);
      await _openShift(database, 'discount-shift');
      final saleItems = [
        for (var index = 0; index < 3; index++)
          {
            ..._item('discount-line-$index', gross: 100),
            'allocated_cart_discount_centavos': allocations[index],
            'net_centavos': 10000 - allocations[index]!,
          },
      ];
      await database.enqueueSale(
        clientSaleId: 'discount-sale',
        shiftId: 'discount-shift',
        sale: {
          ..._sale(
            id: 'discount-sale',
            total: 290,
            items: saleItems,
            payments: [
              _payment(
                id: 'discount-cash',
                method: 'cash',
                tendered: 29000,
                applied: 29000,
              ),
            ],
          ),
          'tax_regime': 'PERCENTAGE_TAX',
          'discount_authorized_by_user_id': 'owner-1',
          'discount_authorized_by_role': 'Owner',
          'discount_reason': 'Store promotion',
          'accountant_review_required': true,
        },
      );
      final persistedItems = await database.db.query(
        'sale_items',
        where: 'sale_id = ?',
        whereArgs: ['discount-sale'],
        orderBy: 'line_index',
      );
      expect(
        persistedItems.map((row) => row['allocated_cart_discount_centavos']),
        [334, 333, 333],
      );
      final header = (await database.db.query(
        'receipts',
        columns: [
          'tax_regime',
          'discount_authorized_by_user_id',
          'discount_authorized_by_role',
          'discount_reason',
        ],
        where: 'client_sale_id = ?',
        whereArgs: ['discount-sale'],
      )).single;
      expect(header['tax_regime'], 'PERCENTAGE_TAX');
      expect(header['discount_authorized_by_user_id'], 'owner-1');
      expect(header['discount_authorized_by_role'], 'Owner');
      expect(header['discount_reason'], 'Store promotion');
      final persistedJson =
          (await database.db.query(
                'offline_sales_queue',
                columns: ['sale_json'],
                where: 'client_sale_id = ?',
                whereArgs: ['discount-sale'],
              )).single['sale_json']
              as String;
      expect(persistedJson, isNot(contains('pin')));
      final itemColumns = (await database.db.rawQuery(
        'PRAGMA table_info(sale_items)',
      )).map((row) => row['name'] as String);
      expect(itemColumns, isNot(contains('pin')));
      await database.closeShift(
        shiftId: 'discount-shift',
        countedCashCents: 29000,
        closedByUserId: 'owner-1',
        closedByRole: 'Owner',
      );
      final snapshot = jsonDecode(
        (await database.db.query(
              'shifts',
              columns: ['z_snapshot_json'],
              where: 'shift_id = ?',
              whereArgs: ['discount-shift'],
            )).single['z_snapshot_json']!
            as String,
      ) as Map<String, dynamic>;
      expect(snapshot['tax_regime_sales'], {'PERCENTAGE_TAX': 1});
      expect(snapshot['accountantReviewRequired'], isTrue);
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

Map<String, dynamic> _sale({
  required String id,
  required double total,
  required List<Map<String, dynamic>> items,
  required List<Map<String, dynamic>> payments,
}) => {
  'client_sale_id': id,
  'status': 'completed',
  'grand_total': total,
  'subtotal': total,
  'sale_items': items,
  'payments': payments,
};

Map<String, dynamic> _item(String id, {required double gross}) => {
  'uuid': id,
  'product_name': 'Product',
  'quantity': 1,
  'line_total': gross,
  'gross_centavos': (gross * 100).round(),
};

Map<String, dynamic> _payment({
  required String id,
  required String method,
  required int tendered,
  required int applied,
  int change = 0,
}) => {
  'payment_id': id,
  'uuid': id,
  'method': method,
  'amount': applied / 100,
  'amount_tendered': tendered / 100,
  'change_amount': change / 100,
  'tendered_centavos': tendered,
  'applied_centavos': applied,
  'change_centavos': change,
};
