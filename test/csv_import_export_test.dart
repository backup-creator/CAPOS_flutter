import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;

import 'package:ca_pos_mobile/core/csv/pos_csv_service.dart';
import 'package:ca_pos_mobile/core/persistence/pos_database.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Ed25519 testAlgorithm;
  late SimpleKeyPair testKeyPair;
  late SimplePublicKey testPublicKey;
  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    testAlgorithm = Ed25519();
    testKeyPair = await testAlgorithm.newKeyPair();
    testPublicKey = await testKeyPair.extractPublicKey();
  });

  test(
    'CSV parser handles Excel BOM, quoted commas, quotes, and booleans',
    () async {
      final database = await _newDatabase(
        licensePublicKeyBytes: testPublicKey.bytes,
      );
      await database.saveCategory({'name': 'Snacks', 'sort_order': 0});
      final service = PosCsvService(database);
      await _activateTestPro(database, testAlgorithm, testKeyPair);
      final csv =
          '\uFEFF${PosCsvService.inventoryHeaders.join(',')}\r\n'
          'SKU-01,0123,"Pancit Canton, ""Original""",Snacks,49.50,10,1,YES\r\n'
          '\r\n';

      final preview = await service.previewProductCsvImport(
        csv,
        mode: CsvDuplicateMode.failOnDuplicate,
      );

      expect(preview.errors, isEmpty);
      expect(preview.validNewCount, 1);
      expect(preview.rows.single.name, 'Pancit Canton, "Original"');
      expect(preview.rows.single.sellingPriceCentavos, 4950);
      expect(preview.rows.single.trackInventory, isTrue);
      expect(preview.rows.single.scPwdEligible, isTrue);
    },
  );

  test('duplicate modes fail, skip, and update existing products', () async {
    final database = await _newDatabase(
      licensePublicKeyBytes: testPublicKey.bytes,
    );
    final category = await database.saveCategory({
      'name': 'Snacks',
      'sort_order': 0,
    });
    await database.saveProduct({
      'name': 'Existing Item',
      'category_id': category['id'],
      'sku': 'SKU-001',
      'selling_price': 50,
      'stock_qty': 10,
      'track_inventory': true,
    });
    const csv = '''sku,barcode,name,category,selling_price,stock_qty,track_inventory,is_sc_pwd_eligible
SKU-001,,Existing Item,Snacks,55.00,20,true,false
SKU-002,,New Item,Snacks,30.00,5,yes,0''';
    final service = PosCsvService(database);
    await _activateTestPro(database, testAlgorithm, testKeyPair);

    final failPreview = await service.previewProductCsvImport(csv);
    expect(failPreview.errors, hasLength(1));
    await expectLater(
      service.commitProductCsvImport(
        failPreview,
        performedBy: const {'id': 1, 'name': 'Owner'},
      ),
      throwsStateError,
    );
    expect(await database.products(), hasLength(1));

    final skipPreview = await service.previewProductCsvImport(
      csv,
      mode: CsvDuplicateMode.skipExisting,
    );
    expect(skipPreview.validNewCount, 1);
    expect(skipPreview.willSkipCount, 1);
    expect(
      await service.commitProductCsvImport(
        skipPreview,
        performedBy: const {'id': 1, 'name': 'Owner'},
      ),
      1,
    );
    expect(await database.products(), hasLength(2));
    expect((await database.productById(1))!['selling_price'], 50);

    final updateDatabase = await _newDatabase(
      licensePublicKeyBytes: testPublicKey.bytes,
    );
    final updateCategory = await updateDatabase.saveCategory({
      'name': 'Snacks',
      'sort_order': 0,
    });
    await updateDatabase.saveProduct({
      'name': 'Existing Item',
      'category_id': updateCategory['id'],
      'sku': 'SKU-001',
      'selling_price': 50,
      'stock_qty': 10,
      'track_inventory': true,
    });
    final updateService = PosCsvService(updateDatabase);
    await _activateTestPro(updateDatabase, testAlgorithm, testKeyPair);
    final updatePreview = await updateService.previewProductCsvImport(
      csv,
      mode: CsvDuplicateMode.updateExisting,
    );
    expect(updatePreview.errors, isEmpty);
    expect(updatePreview.willUpdateCount, 1);
    expect(
      await updateService.commitProductCsvImport(
        updatePreview,
        performedBy: const {'id': 1, 'name': 'Owner'},
      ),
      2,
    );
    expect((await updateDatabase.productById(1))!['selling_price'], 55);
    expect((await updateDatabase.productById(1))!['stock_qty'], '20.00');
    expect(
      await updateDatabase.db.query(
        'stock_movements',
        where: 'reason = ?',
        whereArgs: ['CSV bulk import stock adjustment'],
      ),
      hasLength(1),
    );
  });

  test('in-file duplicates and invalid prices block the full batch', () async {
    final database = await _newDatabase(
      licensePublicKeyBytes: testPublicKey.bytes,
    );
    final service = PosCsvService(database);
    await _activateTestPro(database, testAlgorithm, testKeyPair);
    const csv = '''sku,name,category,selling_price,stock_qty,track_inventory,is_sc_pwd_eligible
SKU-1,Valid,,10.00,1,true,false
SKU-1,Duplicate,,20.00,1,true,false
SKU-3,Invalid,, -10.00,1,true,false''';

    final preview = await service.previewProductCsvImport(
      csv,
      mode: CsvDuplicateMode.skipExisting,
    );
    expect(preview.errors.length, 3);
    expect(preview.errors.map((error) => error.rowNumber).toSet(), {2, 3, 4});
    await expectLater(
      service.commitProductCsvImport(
        preview,
        performedBy: const {'id': 1, 'name': 'Owner'},
      ),
      throwsStateError,
    );
    expect(await database.products(), isEmpty);
  });

  test(
    'single transaction rolls back all rows after a database failure',
    () async {
      final database = await _newDatabase(
        licensePublicKeyBytes: testPublicKey.bytes,
      );
      await database.db.execute('''
      CREATE TRIGGER reject_csv_product
      BEFORE INSERT ON products
      WHEN NEW.sku = 'SKU-2'
      BEGIN
        SELECT RAISE(ABORT, 'simulated import failure');
      END
    ''');
      const csv = '''sku,name,category,selling_price,stock_qty,track_inventory,is_sc_pwd_eligible
SKU-1,First,,10.00,0,true,false
SKU-2,Second,,20.00,0,true,false''';
      final service = PosCsvService(database);
      await _activateTestPro(database, testAlgorithm, testKeyPair);
      final preview = await service.previewProductCsvImport(csv);
      expect(preview.errors, isEmpty);
      await expectLater(
        service.commitProductCsvImport(
          preview,
          performedBy: const {'id': 1, 'name': 'Owner'},
        ),
        throwsA(isA<Exception>()),
      );
      expect(await database.products(), isEmpty);
      expect(await database.db.query('stock_movements'), isEmpty);
    },
  );

  test(
    'inventory CSV round-trips and sales export excludes drawer movements',
    () async {
      final database = await _newDatabase(
        licensePublicKeyBytes: testPublicKey.bytes,
      );
      final category = await database.saveCategory({
        'name': 'Snacks',
        'sort_order': 0,
      });
      await database.saveProduct({
        'name': 'Pancit, Original',
        'category_id': category['id'],
        'sku': 'SKU-1',
        'barcode': '00123',
        'selling_price': 49.5,
        'stock_qty': 10,
        'track_inventory': true,
        'sc_pwd_eligible': true,
      });
      final service = PosCsvService(database, fileDelivery: _FakeCsvDelivery());
      final inventoryCsv = await service.exportInventoryCsv();
      expect(inventoryCsv, contains('"Pancit, Original"'));
      final importDatabase = await _newDatabase(
        licensePublicKeyBytes: testPublicKey.bytes,
      );
      await importDatabase.saveCategory({'name': 'Snacks', 'sort_order': 0});
      final importService = PosCsvService(importDatabase);
      await _activateTestPro(importDatabase, testAlgorithm, testKeyPair);
      final inventoryPreview = await importService.previewProductCsvImport(
        inventoryCsv,
      );
      expect(inventoryPreview.errors, isEmpty);
      await importService.commitProductCsvImport(
        inventoryPreview,
        performedBy: const {'id': 1, 'name': 'Owner'},
      );
      expect((await importDatabase.products()).single['sku'], 'SKU-1');

      final now = DateTime.now().toUtc().toIso8601String();
      await database.db.insert('shifts', {
        'shift_id': 'shift-1',
        'status': 'OPEN',
        'opening_float_cents': 0,
        'opening_float_event_key': 'opening:shift-1',
        'opened_at': now,
      });
      await database.db.insert('receipts', {
        'client_sale_id': 'completed-sale',
        'shift_id': 'shift-1',
        'created_at': now,
        'receipt_json': jsonEncode({
          'sale': {
            'client_sale_id': 'completed-sale',
            'status': 'completed',
            'tax_regime': 'NON_VAT',
            'gross_centavos': 10000,
            'sc_pwd_discount_centavos': 1000,
            'vat_exempt_centavos': 5000,
            'vat_amount_centavos': 0,
            'grand_total': 90.0,
            'sc_pwd_id': 'SC-123',
            'payments': [
              {'method': 'cash', 'applied_centavos': 4000},
              {'method': 'gcash', 'applied_centavos': 5000},
            ],
          },
        }),
      });
      await database.db.insert('receipts', {
        'client_sale_id': 'voided-sale',
        'shift_id': 'shift-1',
        'created_at': now,
        'receipt_json': jsonEncode({
          'sale': {
            'client_sale_id': 'voided-sale',
            'status': 'voided',
            'tax_regime': 'VAT_REGISTERED',
            'gross_centavos': 10000,
            'grand_total': 100.0,
          },
        }),
      });
      await database.db.insert('drawer_movements', {
        'event_key': 'petty-test',
        'shift_id': 'shift-1',
        'movement_type': 'PETTY_CASH_IN',
        'amount_centavos': 5000,
        'source_type': 'PETTY_CASH',
        'source_id': 'petty-1',
        'created_at': now,
      });
      final salesCsv = await service.exportSalesCsv();
      expect(salesCsv, contains('COMPLETED'));
      expect(salesCsv, contains('VOIDED'));
      expect(salesCsv, contains('100.00'));
      expect(salesCsv, contains('10.00'));
      expect(salesCsv, contains('90.00'));
      expect(salesCsv, contains('40.00'));
      expect(salesCsv, contains('50.00'));
      expect(salesCsv, contains('SC-123'));
      expect(salesCsv, isNot(contains('PETTY_CASH')));
      expect(
        await service.deliverCsv('test.csv', 'content'),
        'fake destination',
      );
    },
  );
}

Future<PosDatabase> _newDatabase({List<int>? licensePublicKeyBytes}) async {
  final directory = await Directory.systemTemp.createTemp('ca_pos_csv_test_');
  addTearDown(() => directory.delete(recursive: true));
  final database = await PosDatabase.open(
    databasePath: path.join(directory.path, 'csv.db'),
    licensePublicKeyBytes: licensePublicKeyBytes,
  );
  addTearDown(database.close);
  return database;
}

Future<void> _activateTestPro(
  PosDatabase database,
  Ed25519 algorithm,
  SimpleKeyPair keyPair,
) async {
  final storeUuid = await database.storeUuid();
  await database.saveLocalStoreProfile({
    'store_uuid': storeUuid,
    'store_name': 'CSV test',
  });
  final payload = base64UrlEncode(
    utf8.encode(
      jsonEncode({
        'v': 1,
        'store_uuid': storeUuid,
        'tier': 'PRO',
        'licensee': 'CSV test',
        'issued_at': DateTime.now().toUtc().toIso8601String(),
        'expires_at': null,
      }),
    ),
  ).replaceAll('=', '');
  final signature = await algorithm.sign(
    utf8.encode('CAPOS1.$payload'),
    keyPair: keyPair,
  );
  final token =
      'CAPOS1.$payload.${base64UrlEncode(signature.bytes).replaceAll('=', '')}';
  final result = await database.activateLicense(token);
  if (!result.isPro) {
    throw StateError('Test license activation failed: ${result.errorMessage}');
  }
}

class _FakeCsvDelivery implements CsvFileDelivery {
  @override
  Future<String?> deliver({
    required String fileName,
    required String contents,
  }) async => 'fake destination';
}
