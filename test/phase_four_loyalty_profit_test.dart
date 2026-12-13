import 'dart:convert';
import 'dart:io';

import 'package:ca_pos_mobile/core/csv/pos_csv_service.dart';
import 'package:ca_pos_mobile/core/persistence/pos_database.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

late Ed25519 _testAlgorithm;
late SimpleKeyPair _testKeyPair;
late SimplePublicKey _testPublicKey;

void main() {
  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    _testAlgorithm = Ed25519();
    _testKeyPair = await _testAlgorithm.newKeyPair();
    _testPublicKey = await _testKeyPair.extractPublicKey();
  });

  test('v11 database upgrades to v14 without losing rows', () async {
    final directory = await Directory.systemTemp.createTemp('ca_pos_v11_');
    addTearDown(() => directory.delete(recursive: true));
    final dbPath = '${directory.path}${Platform.pathSeparator}legacy.db';
    final legacy = await databaseFactory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: 11,
        onCreate: (db, _) async {
          await db.execute(
            'CREATE TABLE products (id INTEGER PRIMARY KEY, json TEXT NOT NULL)',
          );
          await db.execute(
            'CREATE TABLE sale_items (id TEXT PRIMARY KEY, json TEXT NOT NULL)',
          );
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
            CREATE TABLE sale_refund_items (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              refund_id TEXT NOT NULL,
              sale_item_id TEXT NOT NULL,
              product_id TEXT,
              variant_id TEXT,
              quantity REAL NOT NULL,
              refund_amount_centavos INTEGER NOT NULL,
              stock_disposition TEXT NOT NULL
            )
          ''');
          await db.insert('products', {
            'id': 7,
            'json': jsonEncode({
              'id': 7,
              'name': 'Legacy product',
              'cost_price': 20,
              'stock_qty': '4.00',
            }),
          });
          await db.insert('sale_items', {
            'id': 'legacy-sale:line',
            'json': jsonEncode({'uuid': 'line', 'unit_cost': 12}),
          });
        },
      ),
    );
    await legacy.close();

    final database = await PosDatabase.open(databasePath: dbPath);
    addTearDown(database.close);
    expect(
      (await database.db.rawQuery('PRAGMA user_version'))
          .single['user_version'],
      16,
    );
    final migratedProduct = (await database.db.query('products')).single;
    expect(migratedProduct['id'], 7);
    expect(migratedProduct['cost_price_centavos'], 2000);
    expect(
      (await database.db.query('sale_items')).single['id'],
      'legacy-sale:line',
    );
    expect(
      (await database.db.query('sale_items')).single['unit_cost_centavos'],
      1200,
    );
    expect(await database.db.query('customers'), isEmpty);
    expect(await database.db.query('loyalty_transactions'), isEmpty);
    expect(
      (await database.db.rawQuery('PRAGMA table_info(sale_items)'))
          .map((row) => row['name']),
      contains('unit_cost_centavos'),
    );
    final refundProductColumn = (await database.db.rawQuery(
      'PRAGMA table_info(sale_refund_items)',
    )).singleWhere((row) => row['name'] == 'product_id');
    expect(refundProductColumn['notnull'], 0);
    await database.db.insert('customers', {
      'id': 'trigger-customer',
      'name': 'Member',
      'points_balance': 1,
      'created_at': DateTime.now().toIso8601String(),
      'updated_at': DateTime.now().toIso8601String(),
    });
    await database.db.insert('loyalty_transactions', {
      'event_key': 'trigger-test',
      'customer_id': 'trigger-customer',
      'transaction_type': 'MANUAL_ADJUST',
      'points_delta': 1,
      'balance_after': 1,
      'created_at': DateTime.now().toIso8601String(),
    });
    await expectLater(
      database.db.update(
        'loyalty_transactions',
        {'reason': 'tamper'},
        where: 'event_key = ?',
        whereArgs: ['trigger-test'],
      ),
      throwsA(isA<DatabaseException>()),
    );
    await expectLater(
      database.db.delete(
        'loyalty_transactions',
        where: 'event_key = ?',
        whereArgs: ['trigger-test'],
      ),
      throwsA(isA<DatabaseException>()),
    );
  });

  test(
    'points earn and redeem are transactional, cash-isolated, and voidable',
    () async {
      final database = await _newDatabase(activatePro: true);
      await _openShift(database, 'points-shift');
      await _saveLoyaltySettings(database);
      final customer = await database.savePointsCustomer(
        name: 'Ate Liza',
        phone: '09170000000',
      );
      await database.db.update(
        'customers',
        {'points_balance': 10},
        where: 'id = ?',
        whereArgs: [customer['id']],
      );

      await database.enqueueSale(
        clientSaleId: 'points-sale',
        shiftId: 'points-shift',
        sale: _sale(
          id: 'points-sale',
          customerId: customer['id'] as String,
          totalCentavos: 10000,
          loyaltyRedeemPoints: 2,
          items: [
            _item('points-line', grossCentavos: 10000, costCentavos: 4000),
          ],
          payments: [
            _payment('points-leg', 'loyalty_points', 200, 200),
            _payment('cash-leg', 'cash', 9800, 9800),
          ],
        ),
      );

      expect(
        (await database.db.query(
          'customers',
          columns: ['points_balance'],
          where: 'id = ?',
          whereArgs: [customer['id']],
        )).single['points_balance'],
        17,
      );
      expect(
        (await database.db.query(
          'loyalty_transactions',
          where: 'sale_id = ?',
          whereArgs: ['points-sale'],
          orderBy: 'id',
        )).map((row) => row['points_delta']),
        [-2, 9],
      );
      expect(await database.drawerBalanceCentavos('points-shift'), 9800);
      expect(
        (await database.db.query(
          'sale_payments',
          where: 'sale_id = ?',
          whereArgs: ['points-sale'],
        )).map((row) => row['tender_method']),
        contains('LOYALTY_POINTS'),
      );
      expect(await database.pendingLoyaltyPointTransactions(), isEmpty);
      await database.markSynced({
        'sales': [
          {'client_sale_id': 'points-sale'},
        ],
      });
      final pendingPoints = await database.pendingLoyaltyPointTransactions();
      expect(pendingPoints.map((row) => row['points_delta']), [-2, 9]);
      await database.markLoyaltyPointTransactionsSynced([
        '${pendingPoints.first['event_key']}',
      ]);
      expect(await database.pendingLoyaltyPointTransactions(), hasLength(1));

      await database.voidReceipt(
        clientSaleId: 'points-sale',
        reason: 'Duplicate sale',
        manager: {'id': 'manager-1', 'role': 'manager'},
      );
      expect(
        (await database.db.query(
          'customers',
          columns: ['points_balance'],
          where: 'id = ?',
          whereArgs: [customer['id']],
        )).single['points_balance'],
        10,
      );
      expect(await database.drawerBalanceCentavos('points-shift'), 0);
      expect(
        (await database.db.query(
          'loyalty_transactions',
          where: 'sale_id = ?',
          whereArgs: ['points-sale'],
        )),
        hasLength(4),
      );
    },
  );

  test('partial refunds claw back earned points and profit uses sale cost snapshots', () async {
    final database = await _newDatabase(activatePro: true);
    await _openShift(database, 'profit-shift');
    await _saveLoyaltySettings(database);
    final customer = await database.savePointsCustomer(name: 'Member');
    final catalogProduct = await database.saveProduct({
      'name': 'Snapshot item',
      'sku': 'SNAP-1',
      'selling_price': 50,
      'cost_price': 20,
      'stock_qty': 3,
      'track_inventory': true,
    });
    final saleTime = DateTime.utc(2025, 3, 10, 12);
    await database.enqueueSale(
      clientSaleId: 'profit-sale',
      shiftId: 'profit-shift',
      sale: _sale(
        id: 'profit-sale',
        customerId: customer['id'] as String,
        totalCentavos: 10000,
        loyaltyRedeemPoints: 0,
        items: [
          _item(
            'profit-line',
            grossCentavos: 10000,
            costCentavos: 2000,
            quantity: 2,
            productId: catalogProduct['id'],
          ),
        ],
        payments: [_payment('profit-cash', 'cash', 10000, 10000)],
        soldAt: saleTime.toIso8601String(),
      ),
      receipt: {
        'client_sale_id': 'profit-sale',
        'created_at': saleTime.toIso8601String(),
        'sale': _sale(
          id: 'profit-sale',
          customerId: customer['id'] as String,
          totalCentavos: 10000,
          loyaltyRedeemPoints: 0,
          items: [
            _item(
              'profit-line',
              grossCentavos: 10000,
              costCentavos: 2000,
              quantity: 2,
              productId: catalogProduct['id'],
            ),
          ],
          payments: [_payment('profit-cash', 'cash', 10000, 10000)],
          soldAt: saleTime.toIso8601String(),
        ),
      },
    );
    await database.db.update(
      'receipts',
      {'created_at': saleTime.toIso8601String()},
      where: 'client_sale_id = ?',
      whereArgs: ['profit-sale'],
    );
    await database.saveProduct({...catalogProduct, 'cost_price': 45});
    expect(
      (await database.db.query(
        'customers',
        columns: ['points_balance'],
        where: 'id = ?',
        whereArgs: [customer['id']],
      )).single['points_balance'],
      10,
    );

    await database.createSaleRefund(
      refundId: 'profit-refund',
      originalSaleId: 'profit-sale',
      refundShiftId: 'profit-shift',
      reason: 'Partial return',
      authorizedBy: {'id': 'owner-1', 'role': 'owner'},
      items: [
        {
          'saleItemId': 'profit-line',
          'quantity': 1,
          'refundAmountCentavos': 5000,
          'stockDisposition': 'DAMAGED',
        },
      ],
      settlements: [
        {
          'id': 'profit-settlement',
          'method': 'CASH',
          'amountCentavos': 5000,
          'state': 'CONFIRMED',
        },
      ],
    );
    expect(
      (await database.db.query(
        'customers',
        columns: ['points_balance'],
        where: 'id = ?',
        whereArgs: [customer['id']],
      )).single['points_balance'],
      5,
    );
    final summary = await database.estimatedProfitSummary(
      startDate: DateTime(2025, 3, 10),
      endDate: DateTime(2025, 3, 10),
    );
    expect(summary['tracked_cost_net_revenue_centavos'], 5000);
    expect(summary['cogs_centavos'], 2000);
    expect(summary['estimated_profit_centavos'], 3000);
  });

  test(
    'manual adjustment enforces balance floor and low-stock threshold',
    () async {
      final database = await _newDatabase(activatePro: true);
      final customer = await database.savePointsCustomer(name: 'Member');
      await expectLater(
        database.adjustCustomerLoyaltyPoints(
          customerId: customer['id'] as String,
          adjustmentId: 'negative-adjustment',
          pointsDelta: -1,
          authorizedBy: {'id': 'owner-1', 'role': 'owner'},
          reason: 'Correction',
        ),
        throwsStateError,
      );
      await database.adjustCustomerLoyaltyPoints(
        customerId: customer['id'] as String,
        adjustmentId: 'positive-adjustment',
        pointsDelta: 5,
        authorizedBy: {'id': 'owner-1', 'role': 'owner'},
        reason: 'Promotion',
      );
      expect(
        (await database.db.query(
          'loyalty_transactions',
          where: 'customer_id = ?',
          whereArgs: [customer['id']],
        )).single['points_delta'],
        5,
      );
      await database.saveProduct({
        'name': 'Low stock item',
        'sku': 'LOW-1',
        'selling_price': 25,
        'stock_qty': 2,
        'track_inventory': true,
        'reorder_level': 3,
      });
      await database.saveProduct({
        'name': 'Not tracked',
        'selling_price': 10,
        'stock_qty': 0,
        'track_inventory': false,
        'reorder_level': 5,
      });
      final lowStock = await database.lowStockProducts();
      expect(lowStock, hasLength(1));
      expect(lowStock.single['name'], 'Low stock item');
    },
  );

  test(
    'inventory CSV preserves optional cost fields and accepts old headers',
    () async {
      final database = await _newDatabase();
      await database.saveProduct({
        'name': 'Costed Item',
        'sku': 'COST-1',
        'selling_price': 20,
        'cost_price': 12.34,
        'stock_qty': 3,
        'track_inventory': true,
        'reorder_level': 5,
      });
      final csv = await PosCsvService(database).exportInventoryCsv();
      final imported = await _newDatabase(activatePro: true);
      final service = PosCsvService(imported);
      final preview = await service.previewProductCsvImport(csv);
      expect(preview.errors, isEmpty);
      await service.commitProductCsvImport(
        preview,
        performedBy: const {'id': 'owner', 'name': 'Owner'},
      );
      final roundTripped = (await imported.products()).single;
      expect(roundTripped['cost_price'], 12.34);
      expect(roundTripped['reorder_level'], 5);

      final existing = await imported.saveProduct({
        'name': 'Older Item',
        'sku': 'OLD-1',
        'selling_price': 10,
        'cost_price': 6,
        'stock_qty': 1,
        'track_inventory': true,
        'reorder_level': 4,
      });
      const olderCsv =
          'sku,name,category,selling_price,stock_qty,track_inventory,is_sc_pwd_eligible\n'
          'OLD-1,Older Item,,11,1,true,false';
      final olderPreview = await service.previewProductCsvImport(
        olderCsv,
        mode: CsvDuplicateMode.updateExisting,
      );
      expect(olderPreview.errors, isEmpty);
      await service.commitProductCsvImport(
        olderPreview,
        performedBy: const {'id': 'owner', 'name': 'Owner'},
      );
      final updated = await imported.productById(existing['id'] as int);
      expect(updated!['cost_price'], 6);
      expect(updated['reorder_level'], 4);
    },
  );
}

Future<PosDatabase> _newDatabase({bool activatePro = false}) async {
  final directory = await Directory.systemTemp.createTemp('ca_pos_v12_');
  addTearDown(() => directory.delete(recursive: true));
  final database = await PosDatabase.open(
    databasePath: '${directory.path}${Platform.pathSeparator}phase4.db',
    licensePublicKeyBytes: _testPublicKey.bytes,
  );
  addTearDown(database.close);
  if (activatePro) await _activateTestPro(database);
  return database;
}

Future<void> _activateTestPro(PosDatabase database) async {
  final storeUuid = await database.storeUuid();
  await database.saveLocalStoreProfile({
    'store_uuid': storeUuid,
    'store_name': 'Phase 4 test',
  });
  final payload = base64UrlEncode(
    utf8.encode(
      jsonEncode({
        'v': 1,
        'store_uuid': storeUuid,
        'tier': 'PRO',
        'licensee': 'Phase 4 test',
        'issued_at': DateTime.now().toUtc().toIso8601String(),
        'expires_at': null,
      }),
    ),
  ).replaceAll('=', '');
  final signature = await _testAlgorithm.sign(
    utf8.encode('CAPOS1.$payload'),
    keyPair: _testKeyPair,
  );
  await database.activateLicense(
    'CAPOS1.$payload.${base64UrlEncode(signature.bytes).replaceAll('=', '')}',
  );
}

Future<void> _openShift(PosDatabase database, String shiftId) =>
    database.setSingleton('current_shift', {
      'uuid': shiftId,
      'status': 'open',
      'opening_cash': 0,
      'opened_at': DateTime.now().toUtc().toIso8601String(),
    });

Future<void> _saveLoyaltySettings(PosDatabase database) =>
    database.db.insert('store_settings', {
      'id': 1,
      'json': jsonEncode({
        'tax_regime': 'NON_VAT',
        'vat_registered': false,
        'vat_rate': 12,
        'loyalty_enabled': true,
        'loyalty_spend_centavos_per_point': 1000,
        'loyalty_redeem_centavos_per_point': 100,
      }),
    }, conflictAlgorithm: ConflictAlgorithm.replace);

Map<String, dynamic> _sale({
  required String id,
  required String customerId,
  required int totalCentavos,
  required int loyaltyRedeemPoints,
  required List<Map<String, dynamic>> items,
  required List<Map<String, dynamic>> payments,
  String? soldAt,
}) => {
  'client_sale_id': id,
  'shift_uuid': id == 'profit-sale' ? 'profit-shift' : 'points-shift',
  'status': 'completed',
  'grand_total': totalCentavos / 100,
  'net_centavos': totalCentavos,
  'customer_id': customerId,
  'loyalty_points_customer_id': customerId,
  'loyalty_redeem_points': loyaltyRedeemPoints,
  'sold_at': soldAt ?? DateTime.now().toUtc().toIso8601String(),
  'sale_items': items,
  'payments': payments,
};

Map<String, dynamic> _item(
  String id, {
  required int grossCentavos,
  required int costCentavos,
  double quantity = 1,
  dynamic productId,
}) => {
  'uuid': id,
  'product_id': ?productId,
  'product_name': 'Product',
  'quantity': quantity,
  'line_total': grossCentavos / 100,
  'gross_centavos': grossCentavos,
  'net_centavos': grossCentavos,
  'unit_cost_centavos': costCentavos,
};

Map<String, dynamic> _payment(
  String id,
  String method,
  int tenderedCentavos,
  int appliedCentavos,
) => {
  'payment_id': id,
  'uuid': id,
  'method': method,
  'amount': appliedCentavos / 100,
  'amount_tendered': tenderedCentavos / 100,
  'change_amount': 0,
  'tendered_centavos': tenderedCentavos,
  'applied_centavos': appliedCentavos,
  'change_centavos': 0,
};
