import 'dart:convert';
import 'dart:io';

import 'package:ca_pos_mobile/core/persistence/pos_database.dart';
import 'package:ca_pos_mobile/core/security/offline_pin.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test(
    'PosDatabase initializes and opens schema v17 with SQLite FFI',
    () async {
      final database = await _newDatabase();
      expect(await database.db.getVersion(), 17);
      expect(
        await database.db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'stock_movements'",
        ),
        isNotEmpty,
      );
      expect(
        await database.db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'shifts'",
        ),
        isNotEmpty,
      );
    },
  );

  test('v5 migration preserves settings, receipts, and sequences', () async {
    final directory = await Directory.systemTemp.createTemp('ca_pos_v5_');
    addTearDown(() => directory.delete(recursive: true));
    final databasePath = path.join(directory.path, 'v5.db');
    final oldDatabase = await databaseFactory.openDatabase(
      databasePath,
      options: OpenDatabaseOptions(
        version: 5,
        onCreate: (db, _) async {
          await db.execute(
            'CREATE TABLE store_settings (id INTEGER PRIMARY KEY, json TEXT NOT NULL)',
          );
          await db.execute(
            'CREATE TABLE products (id INTEGER PRIMARY KEY, json TEXT NOT NULL)',
          );
          await db.execute(
            'CREATE TABLE receipts (client_sale_id TEXT PRIMARY KEY, receipt_json TEXT NOT NULL, created_at TEXT NOT NULL, synced INTEGER NOT NULL DEFAULT 0, reprint_count INTEGER NOT NULL DEFAULT 0, last_reprinted_at TEXT)',
          );
          await db.execute(
            'CREATE TABLE pos_sequences (sequence_key TEXT PRIMARY KEY, last_value INTEGER NOT NULL)',
          );
          await db.execute(
            'CREATE TABLE current_shift (id INTEGER PRIMARY KEY CHECK(id = 1), uuid TEXT, json TEXT)',
          );
          await db.execute(
            'CREATE TABLE business_day (id INTEGER PRIMARY KEY CHECK(id = 1), json TEXT)',
          );
          await db.execute('''
              CREATE TABLE offline_sales_queue (
                client_sale_id TEXT PRIMARY KEY,
                sale_json TEXT NOT NULL,
                created_at TEXT NOT NULL,
                status TEXT NOT NULL DEFAULT 'pending',
                error TEXT
              )
            ''');
          await db.insert('store_settings', {
            'id': 1,
            'json': '{"vat_registered":true,"vat_rate":12}',
          });
          await db.insert('receipts', {
            'client_sale_id': 'old-receipt',
            'receipt_json': '{"receipt_no":"SI-000011"}',
            'created_at': '2025-01-01T10:00:00Z',
          });
          await db.insert('pos_sequences', {
            'sequence_key': 'receipt',
            'last_value': 11,
          });
        },
      ),
    );
    await oldDatabase.close();

    final database = await PosDatabase.open(databasePath: databasePath);
    addTearDown(database.close);
    expect((await database.storeSettings())!['vat_registered'], isTrue);
    expect((await database.receipts()).single['receipt_no'], 'SI-000011');
    expect((await database.db.query('pos_sequences')).single['last_value'], 11);
    expect(
      (await database.db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'stock_movements'",
      )),
      isNotEmpty,
    );
    expect(
      (await database.db.rawQuery('PRAGMA user_version')).first.values.first,
      17,
    );
    expect(
      await database.db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'shifts'",
      ),
      isNotEmpty,
    );
  });

  test('category CRUD generates slugs and protects active products', () async {
    final database = await _newDatabase();
    await _seed(database, withProduct: true);

    final category = await database.saveCategory({
      'name': 'Cold Drinks & Snacks',
      'sort_order': 7,
    });
    expect(category['slug'], 'cold-drinks-snacks');
    expect(category['client_uuid'], isA<String>());
    await expectLater(
      database.deleteCategory(1),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('Reassign or deactivate'),
        ),
      ),
    );

    final product = (await database.productById(1))!;
    await database.saveProduct({...product, 'is_active': false});
    await database.deleteCategory(1);
    expect(await database.categories(), hasLength(1));
    expect((await database.productById(1))!['category_id'], isNull);
  });

  test(
    'product CRUD persists variant UUIDs and only deactivates receipts items',
    () async {
      final database = await _newDatabase();
      await _seed(database);
      final category = await database.saveCategory({
        'name': 'Beverages',
        'sort_order': 0,
      });
      final product = await database.saveProduct({
        'name': 'Tea',
        'category_id': category['id'],
        'sku': 'TEA',
        'barcode': '111',
        'selling_price': 30,
        'cost_price': 10,
        'stock_qty': 0,
        'track_inventory': true,
        'tax_category': 'standard',
        'variants': [
          {
            'name': 'Large',
            'sku': 'TEA-L',
            'barcode': '112',
            'selling_price': 40,
            'cost_price': 15,
          },
        ],
      });
      final variant = (product['variants'] as List).single as Map;
      expect(product['client_uuid'], isA<String>());
      expect(variant['id'], isA<int>());
      expect(variant['client_uuid'], isA<String>());
      expect(variant['barcode'], '112');
      await database.setSingleton('current_shift', {
        'uuid': 'phase-two-shift',
        'status': 'open',
        'opening_cash': 0,
      });

      await database.enqueueSale(
        clientSaleId: 'tea-sale',
        shiftId: 'phase-two-shift',
        sale: {
          'status': 'completed',
          'sale_items': [
            {
              'product_id': product['id'],
              'product_variant_id': variant['id'],
              'variant_name': variant['name'],
              'quantity': 1,
            },
          ],
        },
      );
      final deactivated = await database.deactivateProduct(
        product['id'] as int,
      );
      expect(deactivated['is_active'], isFalse);
      expect(await database.productById(product['id'] as int), isNotNull);
      expect((await database.receipts()).single['sale_items'], isNotEmpty);
    },
  );

  test('stock adjustments atomically update inventory, movement history, and batches', () async {
    final database = await _newDatabase();
    await _seed(database, withProduct: true, allowNegativeStock: false);

    final stockIn = await database.adjustStock(
      productId: 1,
      movementType: 'stock_in',
      quantity: 5,
      unitCost: 4.5,
      batchNumber: 'LOT-1',
      expiryDate: '2027-01-31',
      reason: 'Supplier delivery',
      performedBy: {'id': 9, 'name': 'Owner'},
    );
    expect(stockIn['qty_before'], 2);
    expect(stockIn['qty_after'], 7);
    expect((await database.productById(1))!['stock_qty'], '7.00');
    expect(await database.db.query('product_batches'), hasLength(1));

    final removal = await database.adjustStock(
      productId: 1,
      movementType: 'damage_loss',
      quantity: 2,
      performedBy: {'id': 9, 'name': 'Owner'},
      reason: 'Damaged',
    );
    expect(removal['qty_change'], -2);
    expect((await database.productById(1))!['stock_qty'], '5.00');
    expect(
      await database.stockMovements(productId: 1, movementType: 'stock_in'),
      hasLength(1),
    );
    expect(await database.stockMovements(), hasLength(2));
    await expectLater(
      database.adjustStock(
        productId: 1,
        movementType: 'adjustment_sub',
        quantity: 6,
        performedBy: {'id': 9, 'name': 'Owner'},
      ),
      throwsA(isA<StateError>()),
    );
    expect((await database.productById(1))!['stock_qty'], '5.00');
  });

  test(
    'staff PINs are salted and last active Owner cannot be removed',
    () async {
      final database = await _newDatabase();
      await _seed(database);
      final owner = await database.saveStaff({
        'name': 'Ava Owner',
        'role': 'owner',
        'is_active': true,
      }, pin: '1234');
      final verifier = owner['offline_verifier'] as Map;
      expect(
        verifyOfflinePin(
          pin: '1234',
          salt: verifier['salt'] as String,
          expectedHash: verifier['hash'] as String,
        ),
        isTrue,
      );
      expect(owner['client_uuid'], isA<String>());
      expect(owner.containsKey('pin'), isFalse);

      final cashier = await database.saveStaff({
        'name': 'Kai Cashier',
        'role': 'cashier',
        'is_active': true,
      }, pin: '5678');
      final updatedCashier = await database.saveStaff({
        ...cashier,
        'name': 'Kai Updated',
      }, pin: '9876');
      final updatedVerifier = updatedCashier['offline_verifier'] as Map;
      expect(
        verifyOfflinePin(
          pin: '9876',
          salt: updatedVerifier['salt'] as String,
          expectedHash: updatedVerifier['hash'] as String,
        ),
        isTrue,
      );
      await expectLater(
        database.saveStaff({...owner, 'is_active': false}),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        database.saveStaff({...owner, 'role': 'manager'}),
        throwsA(isA<StateError>()),
      );
      expect((await database.staff()).first['is_active'], isTrue);
    },
  );

  test('store and receipt settings round-trip without creating cloud standalone state', () async {
    final database = await _newDatabase();
    await _seed(database);
    await database.saveBackofficeSettings(
      storeSettings: {
        'allow_negative_stock': false,
        'require_pin_for_line_void': true,
        'vat_registered': true,
        'vat_rate': 10,
      },
      receiptSettings: {
        'store_name': 'Northside Shop',
        'receipt_address': 'Market Road',
        'receipt_contact': '09170000000',
        'tin': '123-456',
        'receipt_header': 'Welcome',
        'receipt_footer_note': 'Thank you',
        'receipt_prefix': 'OR',
        'receipt_paper_width': '80mm',
      },
    );
    expect(await database.storeSettings(), {
      'allow_negative_stock': false,
      'require_pin_for_line_void': true,
      'vat_registered': true,
      'vat_rate': 10,
      'tax_regime': 'VAT_REGISTERED',
      'manual_discount_pin_threshold': 0.0,
      'pos_view_mode': 'TOUCH_TILE',
      'theme_seed_key': 'EMERALD',
      'show_product_images': true,
      'store_logo_blob': null,
      'gcash_qr_blob': null,
      'maya_qr_blob': null,
      'printer_enabled': false,
      'printer_transport': 'NONE',
      'printer_target': null,
      'printer_paper_mm': 58,
      'open_drawer_on_cash': false,
      'drawer_kick_pin': 2,
      'receipt_footer_text': 'Thank you for your purchase!',
    });
    expect(
      (await database.appData('receipt_settings'))!['receipt_prefix'],
      'OR',
    );
    expect((await database.localStoreProfile()), isNull);
    expect((await database.appData('tenant'))!['name'], 'Northside Shop');

    await database.saveLocalStoreProfile({
      'store_uuid': 'local-store',
      'store_name': 'Northside Shop',
    });
    await database.saveBackofficeSettings(
      storeSettings: {
        'allow_negative_stock': false,
        'require_pin_for_line_void': true,
        'vat_registered': true,
        'vat_rate': 10,
      },
      receiptSettings: {
        'store_name': 'Northside Shop',
        'receipt_address': 'Market Road',
        'receipt_contact': '09170000000',
        'tin': '123-456',
        'receipt_prefix': 'OR',
        'receipt_paper_width': '80mm',
      },
      localProfile: await database.localStoreProfile(),
    );
    final profile = await database.localStoreProfile();
    expect(profile!['address'], 'Market Road');
    expect(profile['contact_number'], '09170000000');
    expect(profile['tin'], '123-456');
  });

  test(
    'device settings save without overriding Cloud workspace settings',
    () async {
      final database = await _newDatabase();
      await _seed(database, allowNegativeStock: false);

      await database.saveDeviceSettings(
        settings: {
          'pos_view_mode': 'SCAN_FIRST',
          'theme_seed_key': 'OCEAN',
          'show_product_images': false,
          'printer_enabled': true,
          'printer_transport': 'WINDOWS_SPOOLER',
          'printer_target': 'Front Desk',
          'printer_paper_mm': 58,
          'open_drawer_on_cash': false,
          'drawer_kick_pin': 2,
          'receipt_footer_text': 'Printed on this device',
        },
      );

      var settings = await database.storeSettings();
      expect(settings!['allow_negative_stock'], isFalse);
      expect(settings['pos_view_mode'], 'SCAN_FIRST');
      expect(settings['theme_seed_key'], 'OCEAN');
      expect(settings['printer_target'], 'Front Desk');
      expect(
        (await database.appData('receipt_settings'))!['store_name'],
        'Test Store',
      );

      await _seed(database, allowNegativeStock: true);

      settings = await database.storeSettings();
      expect(settings!['allow_negative_stock'], isTrue);
      expect(settings['pos_view_mode'], 'SCAN_FIRST');
      expect(settings['theme_seed_key'], 'OCEAN');
      expect(settings['printer_target'], 'Front Desk');
    },
  );

  test('backup restores valid data and rejects corrupt files without altering live data', () async {
    final directory = await Directory.systemTemp.createTemp(
      'ca_pos_backup_test_',
    );
    addTearDown(() => directory.delete(recursive: true));
    final database = await PosDatabase.open(
      databasePath: path.join(directory.path, 'live.db'),
    );
    addTearDown(database.close);
    await _seed(database);
    await database.saveAppData('backup_marker', {'value': 'before'});

    final backup = await database.exportBackup();
    addTearDown(() async {
      if (await backup.exists()) await backup.delete();
    });
    expect(backup.path, contains('ca_pos_backup_'));
    expect((await database.appData('last_backup_at'))!['value'], isA<String>());
    await database.saveAppData('backup_marker', {'value': 'after'});
    await database.restoreBackup(backup.path);
    expect((await database.appData('backup_marker'))!['value'], 'before');

    final corrupt = File(path.join(directory.path, 'corrupt.db'));
    await corrupt.writeAsString('not a SQLite database');
    await expectLater(
      database.restoreBackup(corrupt.path),
      throwsA(isA<FormatException>()),
    );
    expect((await database.appData('backup_marker'))!['value'], 'before');
  });

  test('fresh install restore imports standalone profile, sales, sequences, and owner PIN', () async {
    final directory = await Directory.systemTemp.createTemp(
      'ca_pos_fresh_restore_',
    );
    addTearDown(() => directory.delete(recursive: true));

    final source = await PosDatabase.open(
      databasePath: path.join(directory.path, 'source.db'),
    );
    addTearDown(source.close);
    await _seed(
      source,
      withProduct: true,
      localProfile: {
        'store_uuid': 'standalone-store-uuid',
        'store_name': 'Fresh Restore Store',
        'owner_name': 'Local Owner',
        'mode': 'standalone',
      },
    );
    await source.saveStaff({
      'name': 'Local Owner',
      'role': 'owner',
      'is_active': true,
    }, pin: '1234');
    await source.setSingleton('current_shift', {
      'uuid': 'restore-shift',
      'status': 'open',
      'opening_cash': 0,
    });
    await source.db.insert('receipts', {
      'client_sale_id': 'standalone-receipt',
      'shift_id': 'restore-shift',
      'receipt_json': jsonEncode({
        'receipt_no': 'SI-000042',
        'sale_items': [
          {'product_id': 1, 'quantity': 1},
        ],
      }),
      'created_at': '2026-12-10T00:00:00Z',
    });
    await source.db.insert('pos_sequences', {
      'sequence_key': 'receipt:2026-12-10',
      'last_value': 42,
    });
    final backup = await source.exportBackup();
    addTearDown(() async {
      if (await backup.exists()) await backup.delete();
    });

    final fresh = await PosDatabase.open(
      databasePath: path.join(directory.path, 'fresh.db'),
    );
    addTearDown(fresh.close);
    expect(await fresh.isFreshInstall(), isTrue);

    final profile = await fresh.restoreStandaloneBackup(backup.path);
    expect(profile['store_name'], 'Fresh Restore Store');
    expect((await fresh.products()).single['name'], 'Coffee');
    expect((await fresh.receipts()).single['receipt_no'], 'SI-000042');
    expect((await fresh.db.query('pos_sequences')).single['last_value'], 42);
    final owner = (await fresh.staff()).single;
    final verifier = owner['offline_verifier'] as Map;
    expect(
      verifyOfflinePin(
        pin: '1234',
        salt: verifier['salt'] as String,
        expectedHash: verifier['hash'] as String,
      ),
      isTrue,
    );
    expect(await fresh.isFreshInstall(), isFalse);
  });

  test('fresh install restore rejects corrupt and non-CA-POS files without changing data', () async {
    final directory = await Directory.systemTemp.createTemp(
      'ca_pos_invalid_restore_',
    );
    addTearDown(() => directory.delete(recursive: true));
    final fresh = await PosDatabase.open(
      databasePath: path.join(directory.path, 'fresh.db'),
    );
    addTearDown(fresh.close);

    final corrupt = File(path.join(directory.path, 'corrupt.db'));
    await corrupt.writeAsString('not a SQLite database');
    await expectLater(
      fresh.restoreStandaloneBackup(corrupt.path),
      throwsA(isA<FormatException>()),
    );

    final unrelatedPath = path.join(directory.path, 'unrelated.db');
    final unrelated = await databaseFactory.openDatabase(
      unrelatedPath,
      options: OpenDatabaseOptions(
        version: 6,
        onCreate: (db, _) async {
          await db.execute('CREATE TABLE unrelated (id INTEGER)');
        },
      ),
    );
    await unrelated.close();
    await expectLater(
      fresh.restoreStandaloneBackup(unrelatedPath),
      throwsA(isA<FormatException>()),
    );
    expect(await fresh.isFreshInstall(), isTrue);
    expect(await fresh.products(), isEmpty);
    expect(await fresh.localStoreProfile(), isNull);
  });

  test(
    'fresh install restore cannot replace an existing local store',
    () async {
      final database = await _newDatabase();
      await database.saveLocalStoreProfile({
        'store_uuid': 'existing-store',
        'store_name': 'Existing Store',
        'mode': 'standalone',
      });

      await expectLater(
        database.restoreStandaloneBackup('unused.db'),
        throwsA(isA<StateError>()),
      );
      expect(
        (await database.localStoreProfile())!['store_name'],
        'Existing Store',
      );
    },
  );
}

Future<PosDatabase> _newDatabase() async {
  final database = await PosDatabase.open(databasePath: inMemoryDatabasePath);
  addTearDown(database.close);
  return database;
}

Future<void> _seed(
  PosDatabase database, {
  bool withProduct = false,
  bool allowNegativeStock = true,
  Map<String, dynamic>? localProfile,
}) async {
  await database.hydrate({
    'tenant': {'id': 1, 'name': 'Test Store'},
    'entitlements': {},
    'receipt_settings': {'store_name': 'Test Store'},
    'store_settings': {
      'allow_negative_stock': allowNegativeStock,
      'require_pin_for_line_void': false,
      'vat_registered': false,
      'vat_rate': 12,
    },
    'categories': [
      {'id': 1, 'name': 'General', 'slug': 'general', 'sort_order': 0},
    ],
    'products': withProduct
        ? [
            {
              'id': 1,
              'category_id': 1,
              'client_uuid': 'product-one',
              'name': 'Coffee',
              'stock_qty': 2,
              'selling_price': 20,
              'cost_price': 8,
              'track_inventory': true,
              'is_active': true,
              'tax_category': 'standard',
            },
          ]
        : <Map<String, dynamic>>[],
    'staff': [],
    'loyalty_program': null,
    'loyalty_customers': [],
    'business_day': null,
    'current_shift': null,
  }, localProfile: localProfile);
}
