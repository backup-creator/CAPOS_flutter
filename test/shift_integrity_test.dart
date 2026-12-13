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
    'v6 migration maps only receipts with a deterministic known shift',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'ca_pos_v6_shift_',
      );
      addTearDown(() => directory.delete(recursive: true));
      final databasePath = path.join(directory.path, 'legacy.db');
      final legacy = await databaseFactory.openDatabase(
        databasePath,
        options: OpenDatabaseOptions(
          version: 6,
          onCreate: (db, _) async {
            await db.execute('''
            CREATE TABLE receipts (
              client_sale_id TEXT PRIMARY KEY,
              receipt_json TEXT NOT NULL,
              created_at TEXT NOT NULL,
              synced INTEGER NOT NULL DEFAULT 0,
              reprint_count INTEGER NOT NULL DEFAULT 0,
              last_reprinted_at TEXT
            )
          ''');
            await db.execute('''
            CREATE TABLE offline_sales_queue (
              client_sale_id TEXT PRIMARY KEY,
              sale_json TEXT NOT NULL,
              created_at TEXT NOT NULL,
              status TEXT NOT NULL DEFAULT 'pending',
              error TEXT,
              operation TEXT NOT NULL DEFAULT 'sale',
              server_synced_before_void INTEGER NOT NULL DEFAULT 0
            )
          ''');
            await db.execute(
              'CREATE TABLE current_shift (id INTEGER PRIMARY KEY CHECK(id = 1), uuid TEXT, json TEXT)',
            );
            await db.execute(
              'CREATE TABLE business_day (id INTEGER PRIMARY KEY CHECK(id = 1), json TEXT)',
            );
            final knownSale = {
              'client_sale_id': 'known-sale',
              'status': 'completed',
              'shift_uuid': 'closed-shift',
              'grand_total': 20,
              'sale_items': <Map<String, dynamic>>[],
            };
            final unknownSale = {
              'client_sale_id': 'unknown-sale',
              'status': 'completed',
              'shift_uuid': 'unmatched-shift',
              'grand_total': 30,
              'sale_items': <Map<String, dynamic>>[],
            };
            for (final sale in [knownSale, unknownSale]) {
              await db.insert('receipts', {
                'client_sale_id': sale['client_sale_id'],
                'receipt_json': jsonEncode(sale),
                'created_at': '2026-12-10T09:00:00Z',
              });
              await db.insert('offline_sales_queue', {
                'client_sale_id': sale['client_sale_id'],
                'sale_json': jsonEncode(sale),
                'created_at': '2026-12-10T09:00:00Z',
              });
            }
            await db.insert('current_shift', {
              'id': 1,
              'uuid': 'open-shift',
              'json': jsonEncode({
                'uuid': 'open-shift',
                'status': 'open',
                'opening_cash': 50,
                'started_at': '2026-12-10T08:00:00Z',
              }),
            });
            await db.insert('business_day', {
              'id': 1,
              'json': jsonEncode({
                'closed_shifts': [
                  {
                    'uuid': 'closed-shift',
                    'status': 'closed',
                    'opening_cash': 100,
                    'closed_at': '2026-12-09T17:00:00Z',
                    'expected_cash': 100,
                  },
                ],
              }),
            });
          },
        ),
      );
      await legacy.close();

      final database = await PosDatabase.open(databasePath: databasePath);
      addTearDown(database.close);

      expect(await database.db.getVersion(), 16);
      expect(
        (await database.db.query(
          'receipts',
          columns: ['shift_id'],
          where: 'client_sale_id = ?',
          whereArgs: ['known-sale'],
        )).single['shift_id'],
        'closed-shift',
      );
      expect(
        (await database.db.query(
          'receipts',
          columns: ['shift_id'],
          where: 'client_sale_id = ?',
          whereArgs: ['unknown-sale'],
        )).single['shift_id'],
        isNull,
      );
      final pending = await database.pendingSales();
      expect(
        pending.firstWhere(
          (sale) => sale['client_sale_id'] == 'known-sale',
        )['shift_id'],
        'closed-shift',
      );
      expect(
        (await database.db.query('shifts')).map((row) => row['shift_id']),
        containsAll(['closed-shift', 'open-shift']),
      );
      expect(
        (await database.db.rawQuery('PRAGMA index_list(receipts)'))
            .map((row) => row['name']),
        contains('receipts_shift_id_idx'),
      );
      final snapshot = await database.receiptById('unknown-sale');
      expect(snapshot!['client_sale_id'], 'unknown-sale');
      await expectLater(
        database.voidReceipt(
          clientSaleId: 'unknown-sale',
          reason: 'Legacy receipt',
          manager: {'id': 1, 'role': 'owner', 'name': 'Owner'},
        ),
        throwsA(
          isA<PosShiftException>().having(
            (error) => error.code,
            'code',
            PosShiftErrorCode.legacySaleUnbound,
          ),
        ),
      );
      expect(
        (await database.receiptById('unknown-sale'))!['status'],
        'completed',
      );
    },
  );

  test(
    'sales bind to open shifts and closed shifts reject new sales',
    () async {
      final database = await PosDatabase.open(
        databasePath: inMemoryDatabasePath,
      );
      addTearDown(database.close);
      await _openShift(database, id: 'shift-1', openingCash: 500);
      await database.enqueueSale(
        clientSaleId: 'sale-1',
        shiftId: 'shift-1',
        sale: _sale('sale-1', amount: 10, method: 'cash'),
      );
      expect(
        (await database.db.query(
          'receipts',
          columns: ['shift_id'],
          where: 'client_sale_id = ?',
          whereArgs: ['sale-1'],
        )).single['shift_id'],
        'shift-1',
      );

      final snapshot = await database.closeShift(
        shiftId: 'shift-1',
        countedCashCents: 51000,
        closedByUserId: 7,
        closedByRole: 'owner',
      );
      expect(snapshot['expected_cash_cents'], 51000);
      await expectLater(
        database.enqueueSale(
          clientSaleId: 'sale-after-close',
          shiftId: 'shift-1',
          sale: _sale('sale-after-close', amount: 1, method: 'cash'),
        ),
        throwsA(
          isA<PosShiftException>().having(
            (error) => error.code,
            'code',
            PosShiftErrorCode.shiftNotOpen,
          ),
        ),
      );
      await expectLater(
        database.db.insert('receipts', {
          'client_sale_id': 'raw-after-close',
          'shift_id': 'shift-1',
          'receipt_json': '{}',
          'created_at': DateTime.now().toIso8601String(),
        }),
        throwsA(isA<DatabaseException>()),
      );
    },
  );

  test('opening float is recorded once and cannot be changed', () async {
    final database = await PosDatabase.open(databasePath: inMemoryDatabasePath);
    addTearDown(database.close);
    await _openShift(database, id: 'float-shift', openingCash: 125.50);
    expect(
      (await database.db.query(
        'shifts',
        columns: ['opening_float_cents'],
      )).single['opening_float_cents'],
      12550,
    );
    await expectLater(
      database.setSingleton('current_shift', {
        'uuid': 'float-shift',
        'status': 'open',
        'opening_cash': 126,
      }),
      throwsA(
        isA<PosShiftException>().having(
          (error) => error.code,
          'code',
          PosShiftErrorCode.openingFloatAlreadyRecorded,
        ),
      ),
    );
    await expectLater(
      database.db.update(
        'shifts',
        {'opening_float_cents': 12600},
        where: 'shift_id = ?',
        whereArgs: ['float-shift'],
      ),
      throwsA(isA<DatabaseException>()),
    );
  });

  test(
    'close freezes Z snapshot and captures completed and voided totals',
    () async {
      final database = await PosDatabase.open(
        databasePath: inMemoryDatabasePath,
      );
      addTearDown(database.close);
      await _openShift(database, id: 'z-shift', openingCash: 500);
      await database.enqueueSale(
        clientSaleId: 'completed-sale',
        shiftId: 'z-shift',
        sale: _sale('completed-sale', amount: 100, method: 'cash'),
      );
      await database.enqueueSale(
        clientSaleId: 'voided-sale',
        shiftId: 'z-shift',
        sale: _sale('voided-sale', amount: 40, method: 'gcash'),
      );
      await database.voidReceipt(
        clientSaleId: 'voided-sale',
        reason: 'Duplicate order',
        manager: {'id': 7, 'role': 'owner', 'name': 'Owner'},
      );

      final frozen = await database.closeShift(
        shiftId: 'z-shift',
        countedCashCents: 60000,
        closedByUserId: 7,
        closedByRole: 'owner',
        closedAt: DateTime.utc(2026, 12, 10, 12),
      );
      expect(frozen['completed_sales_count'], 1);
      expect(frozen['completed_sales_total_cents'], 10000);
      expect(frozen['voided_sales_count'], 1);
      expect(frozen['voided_sales_total_cents'], 4000);
      expect(frozen['cash_sales_cents'], 10000);
      expect(frozen['gcash_sales_cents'], 0);
      expect(frozen['expected_cash_cents'], 60000);

      final stored = await database.db.query(
        'shifts',
        where: 'shift_id = ?',
        whereArgs: ['z-shift'],
      );
      final snapshotJson = stored.single['z_snapshot_json'] as String;
      expect(jsonDecode(snapshotJson), frozen);
      await expectLater(
        database.db.update(
          'shifts',
          {'z_snapshot_json': '{"tampered":true}'},
          where: 'shift_id = ?',
          whereArgs: ['z-shift'],
        ),
        throwsA(isA<DatabaseException>()),
      );
      expect(
        (await database.db.query(
          'shifts',
          columns: ['z_snapshot_json'],
          where: 'shift_id = ?',
          whereArgs: ['z-shift'],
        )).single['z_snapshot_json'],
        snapshotJson,
      );
    },
  );

  test(
    'void cannot alter a closed shift sale or its frozen snapshot',
    () async {
      final database = await PosDatabase.open(
        databasePath: inMemoryDatabasePath,
      );
      addTearDown(database.close);
      await _openShift(database, id: 'void-shift', openingCash: 0);
      await database.enqueueSale(
        clientSaleId: 'closed-sale',
        shiftId: 'void-shift',
        sale: _sale('closed-sale', amount: 25, method: 'cash'),
      );
      await database.closeShift(
        shiftId: 'void-shift',
        countedCashCents: 2500,
        closedByUserId: 7,
        closedByRole: 'owner',
      );
      final before = await database.receiptById('closed-sale');
      final snapshotBefore = (await database.db.query(
        'shifts',
        columns: ['z_snapshot_json'],
        where: 'shift_id = ?',
        whereArgs: ['void-shift'],
      )).single['z_snapshot_json'];

      await expectLater(
        database.voidReceipt(
          clientSaleId: 'closed-sale',
          reason: 'Late cancellation',
          manager: {'id': 7, 'role': 'owner', 'name': 'Owner'},
        ),
        throwsA(
          isA<PosShiftException>().having(
            (error) => error.code,
            'code',
            PosShiftErrorCode.shiftNotOpen,
          ),
        ),
      );
      expect(await database.receiptById('closed-sale'), before);
      expect(
        (await database.db.query(
          'shifts',
          columns: ['z_snapshot_json'],
          where: 'shift_id = ?',
          whereArgs: ['void-shift'],
        )).single['z_snapshot_json'],
        snapshotBefore,
      );
    },
  );
}

Future<void> _openShift(
  PosDatabase database, {
  required String id,
  required double openingCash,
}) => database.setSingleton('current_shift', {
  'uuid': id,
  'status': 'open',
  'opening_cash': openingCash,
  'started_at': '2026-12-10T08:00:00Z',
  'cashier_id': 7,
  'cashier_role': 'owner',
});

Map<String, dynamic> _sale(
  String id, {
  required double amount,
  required String method,
}) => {
  'client_sale_id': id,
  'status': 'completed',
  'grand_total': amount,
  'subtotal': amount,
  'sale_items': <Map<String, dynamic>>[],
  'payments': [
    {
      'uuid': 'payment-$id',
      'method': method,
      'amount': amount,
      'amount_tendered': amount,
      'change_amount': 0,
    },
  ],
};
