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
    'v7 migration backfills opening floats and preserves frozen Z data',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'ca_pos_v7_ledger_',
      );
      addTearDown(() => directory.delete(recursive: true));
      final databasePath = path.join(directory.path, 'legacy.db');
      final legacy = await databaseFactory.openDatabase(
        databasePath,
        options: OpenDatabaseOptions(
          version: 7,
          onCreate: (db, _) async {
            await db.execute('''
            CREATE TABLE shifts (
              shift_id TEXT PRIMARY KEY,
              status TEXT NOT NULL,
              opening_float_cents INTEGER NOT NULL,
              opening_float_event_key TEXT NOT NULL UNIQUE,
              opened_at TEXT,
              opened_by_user_id TEXT,
              opened_by_role TEXT,
              closed_at TEXT,
              closed_by_user_id TEXT,
              closed_by_role TEXT,
              z_snapshot_json TEXT
            )
          ''');
            await db.execute('''
            CREATE TABLE stock_movements (
              uuid TEXT PRIMARY KEY,
              product_id INTEGER NOT NULL,
              product_name TEXT NOT NULL,
              movement_type TEXT NOT NULL,
              qty_change REAL NOT NULL,
              qty_before REAL NOT NULL,
              qty_after REAL NOT NULL,
              unit_cost REAL,
              batch_number TEXT,
              expiry_date TEXT,
              reason TEXT,
              performed_by_user_id INTEGER,
              performed_by_name TEXT,
              sync_status TEXT NOT NULL DEFAULT 'pending',
              created_at TEXT NOT NULL
            )
          ''');
            await db.insert('shifts', {
              'shift_id': 'closed-legacy',
              'status': 'CLOSED',
              'opening_float_cents': 50000,
              'opening_float_event_key': 'shift:closed-legacy:opening_float',
              'z_snapshot_json': '{"expected_cash_cents":60000}',
            });
          },
        ),
      );
      await legacy.close();

      final database = await PosDatabase.open(databasePath: databasePath);
      addTearDown(database.close);
      expect(await database.db.getVersion(), 16);
      expect(
        (await database.drawerMovements('closed-legacy'))
            .single['amount_centavos'],
        50000,
      );
      final tables = (await database.db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table'",
      )).map((row) => row['name']);
      expect(
        tables,
        containsAll([
          'drawer_movements',
          'sale_refunds',
          'sale_refund_items',
          'refund_settlements',
          'loyalty_transaction_sync',
        ]),
      );
      final snapshot = await database.db.query(
        'shifts',
        columns: ['z_snapshot_json'],
        where: 'shift_id = ?',
        whereArgs: ['closed-legacy'],
      );
      expect(
        snapshot.single['z_snapshot_json'],
        '{"expected_cash_cents":60000}',
      );
    },
  );

  test(
    'v8 migration preserves drawer rows, indexes, and append-only guards',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'ca_pos_v8_petty_',
      );
      addTearDown(() => directory.delete(recursive: true));
      final databasePath = path.join(directory.path, 'legacy.db');
      final legacy = await databaseFactory.openDatabase(
        databasePath,
        options: OpenDatabaseOptions(
          version: 8,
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
              movement_type TEXT NOT NULL CHECK(movement_type IN (
                'OPENING_FLOAT', 'SALE_CASH_IN', 'VOID_CASH_OUT', 'REFUND_CASH_OUT'
              )),
              amount_centavos INTEGER NOT NULL CHECK(
                (movement_type IN ('OPENING_FLOAT', 'SALE_CASH_IN') AND amount_centavos > 0) OR
                (movement_type IN ('VOID_CASH_OUT', 'REFUND_CASH_OUT') AND amount_centavos < 0)
              ),
              source_type TEXT NOT NULL CHECK(source_type IN ('SHIFT', 'SALE', 'VOID', 'REFUND')),
              source_id TEXT NOT NULL,
              authorized_by_user_id TEXT,
              authorized_by_role TEXT,
              reason TEXT,
              created_at TEXT NOT NULL
            )
          ''');
            await db.execute(
              'CREATE INDEX drawer_movements_shift_id_idx ON drawer_movements(shift_id)',
            );
            await db.execute(
              "CREATE UNIQUE INDEX drawer_movements_single_opening_float_idx ON drawer_movements(shift_id) WHERE movement_type = 'OPENING_FLOAT'",
            );
            await db.execute('''
            CREATE TRIGGER drawer_movements_no_update
            BEFORE UPDATE ON drawer_movements
            BEGIN
              SELECT RAISE(ABORT, 'Drawer movements are append-only.');
            END
          ''');
            await db.execute('''
            CREATE TRIGGER drawer_movements_no_delete
            BEFORE DELETE ON drawer_movements
            BEGIN
              SELECT RAISE(ABORT, 'Drawer movements are append-only.');
            END
          ''');
            await db.execute('''
            CREATE TRIGGER drawer_movements_open_shift_only
            BEFORE INSERT ON drawer_movements
            WHEN NOT EXISTS (
              SELECT 1 FROM shifts WHERE shift_id = NEW.shift_id AND status = 'OPEN'
            )
            BEGIN
              SELECT RAISE(ABORT, 'Drawer movements require an open shift.');
            END
          ''');
            await db.insert('shifts', {
              'shift_id': 'migrated-shift',
              'status': 'OPEN',
            });
            await db.insert('drawer_movements', {
              'id': 42,
              'event_key': 'legacy:event',
              'shift_id': 'migrated-shift',
              'movement_type': 'OPENING_FLOAT',
              'amount_centavos': 50000,
              'source_type': 'SHIFT',
              'source_id': 'migrated-shift',
              'authorized_by_user_id': '7',
              'authorized_by_role': 'owner',
              'reason': 'Opening float',
              'created_at': '2026-12-10T08:00:00Z',
            });
          },
        ),
      );
      await legacy.close();

      final database = await PosDatabase.open(databasePath: databasePath);
      addTearDown(database.close);
      expect(await database.db.getVersion(), 16);
      final migrated = (await database.drawerMovements('migrated-shift'))
          .single;
      expect(migrated['id'], 42);
      expect(migrated['event_key'], 'legacy:event');
      expect(migrated['authorized_by_user_id'], '7');
      expect(
        (await database.db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type = 'index' AND name LIKE 'drawer_movements_%'",
        )).map((row) => row['name']),
        containsAll([
          'drawer_movements_shift_id_idx',
          'drawer_movements_single_opening_float_idx',
        ]),
      );
      await expectLater(
        database.db.update(
          'drawer_movements',
          {'reason': 'changed'},
          where: 'id = ?',
          whereArgs: [42],
        ),
        throwsA(isA<DatabaseException>()),
      );
      await expectLater(
        database.db.insert('drawer_movements', {
          'event_key': 'petty_cash:new:in',
          'shift_id': 'migrated-shift',
          'movement_type': 'PETTY_CASH_IN',
          'amount_centavos': 100,
          'source_type': 'PETTY_CASH',
          'source_id': 'new',
          'created_at': DateTime.now().toIso8601String(),
        }),
        completes,
      );
      await expectLater(
        database.db.insert('drawer_movements', {
          'event_key': 'shift:migrated-shift:opening_float:duplicate',
          'shift_id': 'migrated-shift',
          'movement_type': 'OPENING_FLOAT',
          'amount_centavos': 1,
          'source_type': 'SHIFT',
          'source_id': 'migrated-shift',
          'created_at': DateTime.now().toIso8601String(),
        }),
        throwsA(isA<DatabaseException>()),
      );
      await database.db.update(
        'shifts',
        {'status': 'CLOSED'},
        where: 'shift_id = ?',
        whereArgs: ['migrated-shift'],
      );
      await expectLater(
        database.db.insert('drawer_movements', {
          'event_key': 'petty_cash:closed:in',
          'shift_id': 'migrated-shift',
          'movement_type': 'PETTY_CASH_IN',
          'amount_centavos': 100,
          'source_type': 'PETTY_CASH',
          'source_id': 'closed',
          'created_at': DateTime.now().toIso8601String(),
        }),
        throwsA(isA<DatabaseException>()),
      );
    },
  );

  test('petty cash is idempotent and isolated from sales totals', () async {
    final database = await PosDatabase.open(databasePath: inMemoryDatabasePath);
    addTearDown(database.close);
    await _openShift(database, 'petty-shift', openingCash: 500);
    await database.enqueueSale(
      clientSaleId: 'petty-sale',
      shiftId: 'petty-shift',
      sale: _sale(
        id: 'petty-sale',
        total: 251,
        items: const [],
        payments: [
          {'uuid': 'cash-payment', 'method': 'cash', 'amount': 251},
        ],
      ),
    );
    final authorizer = {
      'id': 7,
      'role': 'owner',
      'manager_pin': 'never-store-this-pin',
    };
    expect(
      await database.recordPettyCashMovement(
        pettyCashId: 'float-top-up-1',
        shiftId: 'petty-shift',
        amountCentavos: 20000,
        movementType: PosPettyCashMovementType.cashIn,
        reason: 'Barya top-up',
        authorizedBy: authorizer,
      ),
      isTrue,
    );
    expect(
      await database.recordPettyCashMovement(
        pettyCashId: 'float-top-up-1',
        shiftId: 'petty-shift',
        amountCentavos: 20000,
        movementType: PosPettyCashMovementType.cashIn,
        reason: 'Barya top-up',
        authorizedBy: authorizer,
      ),
      isFalse,
    );
    await expectLater(
      database.recordPettyCashMovement(
        pettyCashId: 'too-much-cash-out',
        shiftId: 'petty-shift',
        amountCentavos: 100000,
        movementType: PosPettyCashMovementType.cashOut,
        reason: 'Exceeds drawer',
        authorizedBy: authorizer,
      ),
      throwsA(
        isA<PosPettyCashException>().having(
          (error) => error.code,
          'code',
          PosPettyCashErrorCode.insufficientDrawerCash,
        ),
      ),
    );
    await database.recordPettyCashMovement(
      pettyCashId: 'ice-bags-1',
      shiftId: 'petty-shift',
      amountCentavos: 8500,
      movementType: PosPettyCashMovementType.cashOut,
      reason: 'Ice and plastic bags',
      authorizedBy: authorizer,
    );

    final movements = await database.drawerMovements('petty-shift');
    expect(
      movements.map((movement) => movement['event_key']),
      containsAll([
        'petty_cash:float-top-up-1:in',
        'petty_cash:ice-bags-1:out',
      ]),
    );
    final pettyRows = movements.where(
      (movement) => movement['source_type'] == 'PETTY_CASH',
    );
    expect(pettyRows.length, 2);
    expect(
      jsonEncode(pettyRows.toList()),
      isNot(contains('never-store-this-pin')),
    );
    expect(pettyRows.first['authorized_by_user_id'], '7');
    expect(pettyRows.first['authorized_by_role'], 'owner');
    expect(pettyRows.first['reason'], 'Barya top-up');
    final summary = await database.drawerSummaryCentavos('petty-shift');
    expect(summary['expectedCashCentavos'], 86600);
    expect(summary['pettyCashInCentavos'], 20000);
    expect(summary['pettyCashOutCentavos'], 8500);
    expect(summary['cashSalesInCentavos'], 25100);

    final frozen = await database.closeShift(
      shiftId: 'petty-shift',
      countedCashCents: 86600,
      closedByUserId: 7,
      closedByRole: 'owner',
    );
    expect(frozen['pettyCashInCentavos'], 20000);
    expect(frozen['pettyCashOutCentavos'], 8500);
    expect(frozen['expectedCashCentavos'], 86600);
    expect(frozen['completed_sales_total_cents'], 25100);
    for (final movementType in PosPettyCashMovementType.values) {
      await expectLater(
        database.recordPettyCashMovement(
          pettyCashId: 'closed-${movementType.name}',
          shiftId: 'petty-shift',
          amountCentavos: 100,
          movementType: movementType,
          reason: 'Closed shift attempt',
          authorizedBy: authorizer,
        ),
        throwsA(
          isA<PosPettyCashException>().having(
            (error) => error.code,
            'code',
            PosPettyCashErrorCode.shiftNotOpen,
          ),
        ),
      );
    }
  });

  test(
    'cash sale and same-shift void write separate atomic ledger entries',
    () async {
      final database = await PosDatabase.open(
        databasePath: inMemoryDatabasePath,
      );
      addTearDown(database.close);
      await _openShift(database, 'void-shift');
      final sale = _sale(
        id: 'void-sale',
        total: 251,
        items: const [],
        payments: [
          {
            'uuid': 'p1',
            'method': 'cash',
            'amount': 251,
            'amount_tendered': 300,
            'change_amount': 49,
          },
        ],
      );
      await database.enqueueSale(
        clientSaleId: 'void-sale',
        shiftId: 'void-shift',
        sale: sale,
      );
      expect(await database.drawerBalanceCentavos('void-shift'), 25100);
      await expectLater(
        database.enqueueSale(
          clientSaleId: 'void-sale',
          shiftId: 'void-shift',
          sale: sale,
        ),
        throwsA(isA<DatabaseException>()),
      );
      await _openShift(database, 'opening-test-shift', openingCash: 1);
      await expectLater(
        database.db.insert('drawer_movements', {
          'event_key': 'shift:opening-test-shift:opening_float:duplicate',
          'shift_id': 'opening-test-shift',
          'movement_type': 'OPENING_FLOAT',
          'amount_centavos': 1,
          'source_type': 'SHIFT',
          'source_id': 'opening-test-shift',
          'created_at': DateTime.now().toIso8601String(),
        }),
        throwsA(isA<DatabaseException>()),
      );
      await database.voidReceipt(
        clientSaleId: 'void-sale',
        reason: 'Duplicate sale',
        manager: {
          'id': 7,
          'role': 'owner',
          'name': 'Owner',
          'manager_pin': 'sensitive-test-pin',
        },
      );
      final movements = await database.drawerMovements('void-shift');
      expect(movements.map((row) => row['event_key']), [
        'sale:void-sale:payment:p1:cash_in',
        'void:void-sale:payment:p1:cash_out',
      ]);
      expect(movements.map((row) => row['amount_centavos']), [25100, -25100]);
      expect(movements.last['authorized_by_user_id'], '7');
      expect(await database.drawerBalanceCentavos('void-shift'), 0);
      final snapshot = await database.closeShift(
        shiftId: 'void-shift',
        countedCashCents: 0,
        closedByUserId: 7,
        closedByRole: 'owner',
      );
      expect(snapshot['completed_sales_total_cents'], 0);
      expect(snapshot['expected_cash_cents'], 0);
      final receipt = await database.receiptById('void-sale');
      expect(jsonEncode(receipt), isNot(contains('manager_pin')));
      expect(jsonEncode(receipt), isNot(contains('sensitive-test-pin')));
      await expectLater(
        database.db.update(
          'drawer_movements',
          {'reason': 'edited'},
          where: 'id = ?',
          whereArgs: [movements.first['id']],
        ),
        throwsA(isA<DatabaseException>()),
      );
      await expectLater(
        database.db.delete(
          'drawer_movements',
          where: 'id = ?',
          whereArgs: [movements.first['id']],
        ),
        throwsA(isA<DatabaseException>()),
      );
      await expectLater(
        database.db.insert('drawer_movements', {
          'event_key': 'closed-shift:event',
          'shift_id': 'void-shift',
          'movement_type': 'SALE_CASH_IN',
          'amount_centavos': 1,
          'source_type': 'SALE',
          'source_id': 'late-sale',
          'created_at': DateTime.now().toIso8601String(),
        }),
        throwsA(isA<DatabaseException>()),
      );
    },
  );

  test(
    'cash payment legs keep stable keys and exclude e-wallet tender',
    () async {
      final database = await PosDatabase.open(
        databasePath: inMemoryDatabasePath,
      );
      addTearDown(database.close);
      await _openShift(database, 'mixed-shift');
      await database.enqueueSale(
        clientSaleId: 'mixed-sale',
        shiftId: 'mixed-shift',
        sale: _sale(
          id: 'mixed-sale',
          total: 850,
          items: [_saleItem(id: 'mixed-line', productId: 1, quantity: 1)],
          payments: [
            {'uuid': 'p1', 'method': 'gcash', 'amount': 500},
            {
              'uuid': 'p2',
              'method': 'cash',
              'amount': 200,
              'amount_tendered': 200,
              'change_amount': 0,
            },
            {
              'uuid': 'p3',
              'method': 'cash',
              'amount': 150,
              'amount_tendered': 200,
              'change_amount': 50,
            },
          ],
        ),
      );
      final entries = await database.drawerMovements('mixed-shift');
      expect(entries.map((row) => row['event_key']), [
        'sale:mixed-sale:payment:p2:cash_in',
        'sale:mixed-sale:payment:p3:cash_in',
      ]);
      expect(entries.map((row) => row['amount_centavos']), [20000, 15000]);
      await expectLater(
        database.db.insert('drawer_movements', {
          'event_key': 'sale:mixed-sale:payment:p2:cash_in',
          'shift_id': 'mixed-shift',
          'movement_type': 'SALE_CASH_IN',
          'amount_centavos': 20000,
          'source_type': 'SALE',
          'source_id': 'mixed-sale',
          'created_at': DateTime.now().toIso8601String(),
        }),
        throwsA(isA<DatabaseException>()),
      );
      expect(await database.drawerBalanceCentavos('mixed-shift'), 35000);
    },
  );

  test(
    'refunds cap quantity and amount, confirm cash once, and track variants',
    () async {
      final database = await PosDatabase.open(
        databasePath: inMemoryDatabasePath,
      );
      addTearDown(database.close);
      await _insertProduct(database, tracked: true, stock: 2, variantStock: 2);
      await _openShift(database, 'old-shift');
      await database.enqueueSale(
        clientSaleId: 'refundable-sale',
        shiftId: 'old-shift',
        sale: _sale(
          id: 'refundable-sale',
          total: 251,
          items: [
            _saleItem(
              id: 'refund-line',
              productId: 1,
              variantId: 8,
              quantity: 2,
              total: 251,
            ),
          ],
          payments: [
            {
              'uuid': 'sale-cash',
              'method': 'cash',
              'amount': 251,
              'amount_tendered': 251,
              'change_amount': 0,
            },
          ],
        ),
        inventoryQuantities: {1: 2},
        allowNegativeStock: false,
      );
      final frozen = await database.closeShift(
        shiftId: 'old-shift',
        countedCashCents: 25100,
        closedByUserId: 7,
        closedByRole: 'owner',
      );
      final frozenJson = (await database.db.query(
        'shifts',
        columns: ['z_snapshot_json'],
        where: 'shift_id = ?',
        whereArgs: ['old-shift'],
      )).single['z_snapshot_json'];
      await _openShift(database, 'refund-shift', openingCash: 500);

      await database.createSaleRefund(
        refundId: 'r1',
        originalSaleId: 'refundable-sale',
        refundShiftId: 'refund-shift',
        reason: 'Returned item',
        authorizedBy: {'id': 7, 'role': 'owner', 'name': 'Owner'},
        items: [
          {
            'saleItemId': 'refund-line',
            'quantity': 1,
            'refundAmountCentavos': 12550,
            'stockDisposition': 'RESTOCK',
          },
        ],
        settlements: [
          {
            'id': 's1',
            'method': 'CASH',
            'amountCentavos': 12550,
            'state': 'CONFIRMED',
          },
        ],
      );
      expect(await database.drawerBalanceCentavos('refund-shift'), 37450);
      expect((await database.productById(1))!['stock_qty'], '1.00');
      final product = await database.productById(1);
      expect((product!['variants'] as List).single['stock_qty'], '1.00');
      expect(
        (await database.refundableSaleLines('refundable-sale'))
            .single['quantity'],
        1,
      );

      await database.createSaleRefund(
        refundId: 'r2',
        originalSaleId: 'refundable-sale',
        refundShiftId: 'refund-shift',
        reason: 'Cash payout pending',
        authorizedBy: {'id': 7, 'role': 'owner'},
        items: [
          {
            'saleItemId': 'refund-line',
            'quantity': 1,
            'refundAmountCentavos': 12550,
            'stockDisposition': 'DAMAGED',
          },
        ],
        settlements: [
          {
            'id': 's2',
            'method': 'CASH',
            'amountCentavos': 12550,
            'state': 'PENDING',
          },
        ],
      );
      expect(await database.drawerBalanceCentavos('refund-shift'), 37450);
      expect((await database.productById(1))!['stock_qty'], '1.00');
      await database.confirmRefundSettlement(settlementId: 's2');
      await database.confirmRefundSettlement(settlementId: 's2');
      expect(await database.drawerBalanceCentavos('refund-shift'), 24900);
      expect(
        (await database.drawerMovements('refund-shift'))
            .where(
              (row) => row['event_key'] == 'refund:r2:settlement:s2:cash_out',
            )
            .length,
        1,
      );
      expect(await database.refundableSaleLines('refundable-sale'), isEmpty);
      expect(
        ((await database.productById(1))!['variants'] as List)
            .single['stock_qty'],
        '1.00',
      );
      await expectLater(
        database.createSaleRefund(
          refundId: 'r3',
          originalSaleId: 'refundable-sale',
          refundShiftId: 'refund-shift',
          reason: 'Over refund',
          authorizedBy: {'id': 7, 'role': 'owner'},
          items: [
            {
              'saleItemId': 'refund-line',
              'quantity': 1,
              'refundAmountCentavos': 1,
              'stockDisposition': 'RESTOCK',
            },
          ],
          settlements: [
            {'id': 's3', 'method': 'CASH', 'amountCentavos': 1},
          ],
        ),
        throwsA(isA<PosRefundException>()),
      );
      expect(
        await database.db.query(
          'sale_refunds',
          where: 'id = ?',
          whereArgs: ['r3'],
        ),
        isEmpty,
      );
      expect(
        (await database.db.query(
          'shifts',
          columns: ['z_snapshot_json'],
          where: 'shift_id = ?',
          whereArgs: ['old-shift'],
        )).single['z_snapshot_json'],
        frozenJson,
      );
      expect(frozen['expected_cash_cents'], 25100);
    },
  );

  test(
    'legacy unbound receipts can only use the controlled refund flow',
    () async {
      final database = await PosDatabase.open(
        databasePath: inMemoryDatabasePath,
      );
      addTearDown(database.close);
      await _insertProduct(database, tracked: false, stock: 0);
      await _openShift(database, 'current-shift');
      await database.db.execute('DROP TRIGGER receipts_shift_guard_insert');
      final legacySale = _sale(
        id: 'legacy-sale',
        total: 25,
        items: [
          _saleItem(id: 'legacy-line', productId: 1, quantity: 1, total: 25),
        ],
        payments: [],
      );
      await database.db.insert('receipts', {
        'client_sale_id': 'legacy-sale',
        'shift_id': null,
        'receipt_json': jsonEncode(legacySale),
        'created_at': DateTime.now().toUtc().toIso8601String(),
      });
      await expectLater(
        database.voidReceipt(
          clientSaleId: 'legacy-sale',
          reason: 'Wrong path',
          manager: {'id': 7, 'role': 'owner'},
        ),
        throwsA(isA<PosShiftException>()),
      );
      await database.createSaleRefund(
        refundId: 'legacy-refund',
        originalSaleId: 'legacy-sale',
        refundShiftId: 'current-shift',
        reason: 'Legacy receipt return',
        authorizedBy: {'id': 7, 'role': 'owner'},
        items: [
          {
            'saleItemId': 'legacy-line',
            'quantity': 1,
            'refundAmountCentavos': 2500,
            'stockDisposition': 'RESTOCK',
          },
        ],
        settlements: [
          {
            'id': 'legacy-settlement',
            'method': 'GCASH',
            'amountCentavos': 2500,
          },
        ],
      );
      expect(await database.drawerBalanceCentavos('current-shift'), 0);
      expect((await database.db.query('drawer_movements')), isEmpty);
      expect(
        (await database.db.query('refund_settlements')).single['refund_method'],
        'GCASH',
      );
    },
  );

  test(
    'refundable line amounts reconcile discounts to the sale total',
    () async {
      final database = await PosDatabase.open(
        databasePath: inMemoryDatabasePath,
      );
      addTearDown(database.close);
      await _openShift(database, 'discount-shift');
      await database.enqueueSale(
        clientSaleId: 'discount-sale',
        shiftId: 'discount-shift',
        sale: _sale(
          id: 'discount-sale',
          total: 10,
          items: [
            _saleItem(
              id: 'discount-line-1',
              productId: 1,
              quantity: 1,
              total: 6,
            ),
            _saleItem(
              id: 'discount-line-2',
              productId: 2,
              quantity: 1,
              total: 6,
            ),
          ],
          payments: [
            {'uuid': 'gcash-p1', 'method': 'gcash', 'amount': 10},
          ],
        ),
      );
      final lines = await database.refundableSaleLines('discount-sale');
      expect(lines.map((line) => line['remaining_amount_centavos']), [
        500,
        500,
      ]);
    },
  );
}

Future<void> _openShift(
  PosDatabase database,
  String id, {
  double openingCash = 0,
}) async {
  await database.setSingleton('current_shift', {
    'uuid': id,
    'status': 'open',
    'opening_cash': openingCash,
    'opened_at': DateTime.utc(2026, 12, 10).toIso8601String(),
  });
}

Future<void> _insertProduct(
  PosDatabase database, {
  required bool tracked,
  required double stock,
  double? variantStock,
}) async {
  final product = <String, dynamic>{
    'id': 1,
    'name': 'Widget',
    'track_inventory': tracked,
    'stock_qty': stock.toStringAsFixed(2),
    'variants': [
      {
        'id': 8,
        'name': 'Variant',
        if (variantStock != null) 'stock_qty': variantStock.toStringAsFixed(2),
      },
    ],
  };
  await database.db.insert('products', {
    'id': 1,
    'name': 'Widget',
    'sku': null,
    'barcode': null,
    'stock_qty': stock,
    'selling_price': 125.5,
    'json': jsonEncode(product),
  });
}

Map<String, dynamic> _sale({
  required String id,
  required double total,
  required List<Map<String, dynamic>> items,
  required List<Map<String, dynamic>> payments,
}) => {
  'client_sale_id': id,
  'status': 'completed',
  'grand_total': total,
  'sale_items': items,
  'payments': payments,
};

Map<String, dynamic> _saleItem({
  required String id,
  required int productId,
  required double quantity,
  double total = 125.5,
  int? variantId,
}) => {
  'uuid': id,
  'product_id': productId,
  'product_variant_id': variantId,
  'product_name': 'Widget',
  'quantity': quantity,
  'line_total': total,
};
