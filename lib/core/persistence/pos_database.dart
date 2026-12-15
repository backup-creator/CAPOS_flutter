import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show databaseFactoryFfi, sqfliteFfiInit;
import 'package:uuid/uuid.dart';

import '../models/offline_sale.dart';
import '../media/pos_image_codec.dart';
import '../licensing/cloud_entitlements.dart';
import '../security/offline_pin.dart';
import '../licensing/offline_license_verifier.dart';
import '../licensing/store_entitlements.dart';
import '../licensing/capos_public_key.dart';

bool _ffiDatabaseFactoryInitialized = false;

enum PosShiftErrorCode {
  shiftNotFound,
  shiftNotOpen,
  shiftAlreadyClosed,
  legacySaleUnbound,
  openingFloatAlreadyRecorded,
}

enum PosRefundErrorCode {
  shiftNotFound,
  shiftNotOpen,
  saleNotFound,
  saleNotRefundable,
  overRefund,
  invalidRefund,
  settlementNotFound,
}

enum PosPettyCashMovementType { cashIn, cashOut }

enum PosPettyCashErrorCode {
  invalidAmount,
  invalidReason,
  invalidAuthorization,
  shiftNotFound,
  shiftNotOpen,
  insufficientDrawerCash,
}

class PosShiftException extends StateError {
  PosShiftException(this.code, super.message);

  final PosShiftErrorCode code;
}

class PosRefundException extends StateError {
  PosRefundException(this.code, super.message);

  final PosRefundErrorCode code;
}

class PosPettyCashException extends StateError {
  PosPettyCashException(this.code, super.message);

  final PosPettyCashErrorCode code;
}

void initializePosDatabaseFactory() {
  if (!kIsWeb && (Platform.isWindows || Platform.isLinux)) {
    if (!_ffiDatabaseFactoryInitialized) {
      sqfliteFfiInit();
      _ffiDatabaseFactoryInitialized = true;
    }
    databaseFactory = databaseFactoryFfi;
  }
}

class PosDatabase {
  PosDatabase._(this._db, this.databasePath, this._licensePublicKeyBytes);

  Database _db;
  final String databasePath;
  final List<int>? _licensePublicKeyBytes;

  Database get db => _db;

  static Future<PosDatabase> open({
    String? databasePath,
    List<int>? licensePublicKeyBytes,
  }) async {
    initializePosDatabaseFactory();
    final filePath = databasePath ?? await defaultDatabasePath();
    if (filePath != ':memory:') {
      await Directory(path.dirname(filePath)).create(recursive: true);
    }
    final database = await _openDatabase(filePath);
    return PosDatabase._(database, filePath, licensePublicKeyBytes);
  }

  static Future<String> defaultDatabasePath() async {
    initializePosDatabaseFactory();
    if (!kIsWeb && (Platform.isWindows || Platform.isLinux)) {
      final supportDirectory = await getApplicationSupportDirectory();
      return path.join(supportDirectory.path, 'databases', 'ca_pos_mobile.db');
    }
    return path.join(await getDatabasesPath(), 'ca_pos_mobile.db');
  }

  static Future<Database> _openDatabase(String filePath) => openDatabase(
    filePath,
    version: 17,
    onCreate: (database, version) async {
      await _createContractTables(database);
      await database.execute('''
          CREATE TABLE app_data (
            key TEXT PRIMARY KEY,
            json TEXT NOT NULL
          )
        ''');
      await _createStoreSettingsTable(database);
      await _createLocalProfileTable(database);
      await database.execute('''
          CREATE TABLE categories (
            id INTEGER PRIMARY KEY,
            name TEXT NOT NULL,
            slug TEXT NOT NULL,
            sort_order INTEGER NOT NULL,
            color TEXT,
            json TEXT NOT NULL
          )
        ''');
      await database.execute('''
          CREATE TABLE products (
            id INTEGER PRIMARY KEY,
            category_id INTEGER,
            name TEXT NOT NULL,
            sku TEXT,
            barcode TEXT,
            stock_qty REAL NOT NULL DEFAULT 0,
            selling_price REAL NOT NULL DEFAULT 0,
            cost_price_centavos INTEGER,
            reorder_level REAL,
            image_blob BLOB,
            json TEXT NOT NULL
          )
        ''');
      await database.execute('''
          CREATE TABLE staff (
            id INTEGER PRIMARY KEY,
            name TEXT NOT NULL,
            role TEXT NOT NULL,
            offline_verifier TEXT,
            json TEXT NOT NULL
          )
        ''');
      await database.execute('''
          CREATE TABLE loyalty_customers (
            id INTEGER PRIMARY KEY,
            name TEXT NOT NULL,
            phone TEXT NOT NULL,
            stamps_balance INTEGER NOT NULL DEFAULT 0,
            json TEXT NOT NULL
          )
        ''');
      await database.execute(
        'CREATE TABLE loyalty_program (id INTEGER PRIMARY KEY CHECK(id = 1), json TEXT)',
      );
      await database.execute(
        'CREATE TABLE business_day (id INTEGER PRIMARY KEY CHECK(id = 1), json TEXT)',
      );
      await database.execute(
        'CREATE TABLE current_shift (id INTEGER PRIMARY KEY CHECK(id = 1), uuid TEXT, json TEXT)',
      );
      await database.execute('''
          CREATE TABLE offline_sales_queue (
            client_sale_id TEXT PRIMARY KEY,
            sale_json TEXT NOT NULL,
            created_at TEXT NOT NULL,
            status TEXT NOT NULL DEFAULT 'pending',
            error TEXT,
            operation TEXT NOT NULL DEFAULT 'sale',
            server_synced_before_void INTEGER NOT NULL DEFAULT 0,
            tax_regime TEXT,
            gross_centavos INTEGER,
            line_discount_centavos INTEGER,
            allocated_cart_discount_centavos INTEGER,
            sc_pwd_discount_centavos INTEGER,
            vat_exempt_centavos INTEGER,
            vat_amount_centavos INTEGER,
            net_centavos INTEGER,
            sc_pwd_id TEXT,
            sc_pwd_name TEXT,
            discount_authorized_by_user_id TEXT,
            discount_authorized_by_role TEXT,
            discount_reason TEXT
          )
        ''');
      await database.execute('''
          CREATE TABLE receipts (
            client_sale_id TEXT PRIMARY KEY,
            receipt_json TEXT NOT NULL,
            created_at TEXT NOT NULL,
            synced INTEGER NOT NULL DEFAULT 0,
            reprint_count INTEGER NOT NULL DEFAULT 0,
            last_reprinted_at TEXT,
            tax_regime TEXT,
            gross_centavos INTEGER,
            line_discount_centavos INTEGER,
            allocated_cart_discount_centavos INTEGER,
            sc_pwd_discount_centavos INTEGER,
            vat_exempt_centavos INTEGER,
            vat_amount_centavos INTEGER,
            net_centavos INTEGER,
            sc_pwd_id TEXT,
            sc_pwd_name TEXT,
            discount_authorized_by_user_id TEXT,
            discount_authorized_by_role TEXT,
            discount_reason TEXT
          )
        ''');
      await _createPhaseOneTables(database);
      await _createPhaseTwoTables(database);
      await _createPhaseThreeTables(database);
      await _createPhaseFourTables(database);
      await _createPhaseSixTables(database);
      await _createPhaseSevenTables(database);
      await _createPhaseEightTables(database);
      await _createPhaseNineTables(database);
      await _createPhaseTenTables(database);
      await _createPhaseElevenTables(database);
    },
    onUpgrade: (database, oldVersion, newVersion) async {
      if (oldVersion < 2) await _createContractTables(database);
      if (oldVersion < 3) await _createStoreSettingsTable(database);
      if (oldVersion < 4) await _createLocalProfileTable(database);
      if (oldVersion < 5) await _upgradePhaseOne(database);
      if (oldVersion < 6) await _upgradePhaseTwo(database);
      if (oldVersion < 7) await _upgradePhaseThree(database);
      if (oldVersion < 8) await _upgradePhaseFour(database);
      if (oldVersion < 9) await _upgradePhaseFive(database);
      if (oldVersion < 10) await _upgradePhaseSix(database);
      if (oldVersion < 11) await _upgradePhaseSeven(database);
      if (oldVersion < 12) await _upgradePhaseEight(database);
      if (oldVersion < 13) await _upgradePhaseNine(database);
      if (oldVersion < 14) await _upgradePhaseTen(database);
      if (oldVersion < 15) await _upgradePhaseEleven(database);
      if (oldVersion < 16) {
        if (!await _tableExists(database, 'loyalty_transactions')) {
          await _createPhaseEightTables(database);
        }
        await _createLoyaltyPointSyncTable(database);
      }
      if (oldVersion < 17) await _upgradePhaseTwelve(database);
    },
  );

  static Future<void> _createContractTables(DatabaseExecutor database) async {
    await database.execute(
      'CREATE TABLE IF NOT EXISTS tenant (id INTEGER PRIMARY KEY CHECK(id = 1), json TEXT)',
    );
    await database.execute(
      'CREATE TABLE IF NOT EXISTS entitlements (id INTEGER PRIMARY KEY CHECK(id = 1), json TEXT)',
    );
    await database.execute(
      'CREATE TABLE IF NOT EXISTS receipt_settings (id INTEGER PRIMARY KEY CHECK(id = 1), json TEXT)',
    );
    await database.execute('''
      CREATE TABLE IF NOT EXISTS product_batches (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        product_id INTEGER NOT NULL,
        batch_number TEXT,
        expiry_date TEXT,
        qty_change REAL,
        qty_after REAL,
        json TEXT NOT NULL
      )
    ''');
  }

  static Future<void> _createStoreSettingsTable(
    DatabaseExecutor database,
  ) async {
    await database.execute('''
      CREATE TABLE IF NOT EXISTS store_settings (
        id INTEGER PRIMARY KEY CHECK(id = 1),
        allow_negative_stock INTEGER,
        require_pin_for_line_void INTEGER,
        vat_registered INTEGER,
        vat_rate REAL,
        tax_regime TEXT,
        store_logo_blob BLOB,
        gcash_qr_blob BLOB,
        maya_qr_blob BLOB,
        pos_view_mode TEXT NOT NULL DEFAULT 'TOUCH_TILE',
        theme_seed_key TEXT NOT NULL DEFAULT 'EMERALD',
        show_product_images INTEGER NOT NULL DEFAULT 1,
        printer_enabled INTEGER NOT NULL DEFAULT 0,
        printer_transport TEXT NOT NULL DEFAULT 'NONE',
        printer_target TEXT,
        printer_paper_mm INTEGER NOT NULL DEFAULT 58,
        open_drawer_on_cash INTEGER NOT NULL DEFAULT 0,
        drawer_kick_pin INTEGER NOT NULL DEFAULT 2,
        receipt_footer_text TEXT NOT NULL DEFAULT 'Thank you for your purchase!',
        json TEXT NOT NULL
      )
    ''');
  }

  static Future<void> _createLocalProfileTable(
    DatabaseExecutor database,
  ) async {
    await database.execute('''
      CREATE TABLE IF NOT EXISTS local_profile (
        id INTEGER PRIMARY KEY CHECK(id = 1),
        json TEXT NOT NULL
      )
    ''');
  }

  static Future<void> _createPhaseOneTables(DatabaseExecutor database) async {
    await database.execute('''
      CREATE TABLE IF NOT EXISTS cart_void_logs (
        uuid TEXT PRIMARY KEY,
        business_day_id TEXT,
        shift_uuid TEXT,
        product_id INTEGER NOT NULL,
        product_name TEXT NOT NULL,
        variant_name TEXT,
        qty_removed REAL NOT NULL,
        unit_price REAL NOT NULL,
        line_value REAL NOT NULL,
        authorized_by_user_id INTEGER,
        authorized_by_name TEXT,
        reason TEXT NOT NULL,
        created_at TEXT NOT NULL
      )
    ''');
    await database.execute('''
      CREATE TABLE IF NOT EXISTS pos_sequences (
        sequence_key TEXT PRIMARY KEY,
        last_value INTEGER NOT NULL
      )
    ''');
  }

  static Future<void> _upgradePhaseOne(DatabaseExecutor database) async {
    await _createPhaseOneTables(database);
    final columns = (await database.rawQuery('PRAGMA table_info(receipts)'))
        .map((row) => row['name'])
        .whereType<String>()
        .toSet();
    if (!columns.contains('reprint_count')) {
      await database.execute(
        'ALTER TABLE receipts ADD COLUMN reprint_count INTEGER NOT NULL DEFAULT 0',
      );
    }

    if (!columns.contains('last_reprinted_at')) {
      await database.execute(
        'ALTER TABLE receipts ADD COLUMN last_reprinted_at TEXT',
      );
    }
    final queueColumns = (await database.rawQuery(
      'PRAGMA table_info(offline_sales_queue)',
    )).map((row) => row['name']).whereType<String>().toSet();
    if (!queueColumns.contains('operation')) {
      await database.execute(
        "ALTER TABLE offline_sales_queue ADD COLUMN operation TEXT NOT NULL DEFAULT 'sale'",
      );
    }
    if (!queueColumns.contains('server_synced_before_void')) {
      await database.execute(
        'ALTER TABLE offline_sales_queue ADD COLUMN server_synced_before_void INTEGER NOT NULL DEFAULT 0',
      );
    }
  }

  static Future<void> _createPhaseTwoTables(DatabaseExecutor database) =>
      database.execute('''
        CREATE TABLE IF NOT EXISTS stock_movements (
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

  static Future<void> _upgradePhaseTwo(DatabaseExecutor database) async {
    await _createPhaseTwoTables(database);
  }

  static Future<void> _createPhaseThreeTables(DatabaseExecutor database) async {
    await database.execute('''
      CREATE TABLE IF NOT EXISTS shifts (
        shift_id TEXT PRIMARY KEY,
        status TEXT NOT NULL CHECK(status IN ('OPEN', 'CLOSED')),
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
    final receiptColumns = (await database.rawQuery(
      'PRAGMA table_info(receipts)',
    )).map((row) => row['name']).whereType<String>().toSet();
    if (!receiptColumns.contains('shift_id')) {
      await database.execute('ALTER TABLE receipts ADD COLUMN shift_id TEXT');
    }
    final queueColumns = (await database.rawQuery(
      'PRAGMA table_info(offline_sales_queue)',
    )).map((row) => row['name']).whereType<String>().toSet();
    if (!queueColumns.contains('shift_id')) {
      await database.execute(
        'ALTER TABLE offline_sales_queue ADD COLUMN shift_id TEXT',
      );
    }
    await _migrateLegacyShiftRecords(database);
    await _createPhaseThreeGuards(database);
  }

  static Future<void> _upgradePhaseThree(DatabaseExecutor database) =>
      _createPhaseThreeTables(database);

  static Future<void> _createPhaseFourTables(DatabaseExecutor database) async {
    await _createPhaseTwoTables(database);
    await _createDrawerMovementsTable(database);
    await database.execute('''
      CREATE INDEX IF NOT EXISTS drawer_movements_shift_id_idx
      ON drawer_movements(shift_id)
    ''');
    await database.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS drawer_movements_single_opening_float_idx
      ON drawer_movements(shift_id) WHERE movement_type = 'OPENING_FLOAT'
    ''');
    await database.execute('''
      CREATE TABLE IF NOT EXISTS sale_refunds (
        id TEXT PRIMARY KEY,
        original_sale_id TEXT NOT NULL,
        refund_shift_id TEXT NOT NULL,
        total_refund_centavos INTEGER NOT NULL CHECK(total_refund_centavos > 0),
        reason TEXT NOT NULL,
        authorized_by_user_id TEXT NOT NULL,
        authorized_by_role TEXT NOT NULL,
        created_at TEXT NOT NULL
      )
    ''');
    await database.execute('''
      CREATE INDEX IF NOT EXISTS sale_refunds_original_sale_id_idx
      ON sale_refunds(original_sale_id)
    ''');
    await database.execute('''
      CREATE TABLE IF NOT EXISTS sale_refund_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        refund_id TEXT NOT NULL REFERENCES sale_refunds(id),
        sale_item_id TEXT NOT NULL,
        product_id TEXT NOT NULL,
        variant_id TEXT,
        quantity REAL NOT NULL CHECK(quantity > 0),
        refund_amount_centavos INTEGER NOT NULL CHECK(refund_amount_centavos > 0),
        stock_disposition TEXT NOT NULL CHECK(stock_disposition IN ('RESTOCK', 'DAMAGED'))
      )
    ''');
    await database.execute('''
      CREATE INDEX IF NOT EXISTS sale_refund_items_refund_id_idx
      ON sale_refund_items(refund_id)
    ''');
    await database.execute('''
      CREATE INDEX IF NOT EXISTS sale_refund_items_sale_item_id_idx
      ON sale_refund_items(sale_item_id)
    ''');
    await database.execute('''
      CREATE TABLE IF NOT EXISTS refund_settlements (
        id TEXT PRIMARY KEY,
        refund_id TEXT NOT NULL REFERENCES sale_refunds(id),
        refund_method TEXT NOT NULL,
        amount_centavos INTEGER NOT NULL CHECK(amount_centavos > 0),
        settlement_state TEXT NOT NULL CHECK(settlement_state IN ('PENDING', 'CONFIRMED')),
        confirmed_at TEXT,
        created_at TEXT NOT NULL
      )
    ''');
    await database.execute('''
      CREATE INDEX IF NOT EXISTS refund_settlements_refund_id_idx
      ON refund_settlements(refund_id)
    ''');

    final stockColumns = (await database.rawQuery(
      'PRAGMA table_info(stock_movements)',
    )).map((row) => row['name']).whereType<String>().toSet();
    if (!stockColumns.contains('variant_id')) {
      await database.execute(
        'ALTER TABLE stock_movements ADD COLUMN variant_id TEXT',
      );
    }
    if (!stockColumns.contains('source_id')) {
      await database.execute(
        'ALTER TABLE stock_movements ADD COLUMN source_id TEXT',
      );
    }

    await database.execute('''
      INSERT OR IGNORE INTO drawer_movements (
        event_key, shift_id, movement_type, amount_centavos, source_type,
        source_id, created_at
      )
      SELECT opening_float_event_key, shift_id, 'OPENING_FLOAT',
             opening_float_cents, 'SHIFT', shift_id,
             COALESCE(opened_at, CURRENT_TIMESTAMP)
      FROM shifts
      WHERE opening_float_cents > 0
    ''');
    await _backfillSaleDrawerMovements(database);
    await _createPhaseFourGuards(database);
  }

  static Future<void> _createDrawerMovementsTable(DatabaseExecutor database) =>
      database.execute('''
      CREATE TABLE IF NOT EXISTS drawer_movements (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        event_key TEXT NOT NULL UNIQUE,
        shift_id TEXT NOT NULL,
        movement_type TEXT NOT NULL CHECK(movement_type IN (
          'OPENING_FLOAT', 'SALE_CASH_IN', 'VOID_CASH_OUT',
          'REFUND_CASH_OUT', 'PETTY_CASH_IN', 'PETTY_CASH_OUT'
        )),
        amount_centavos INTEGER NOT NULL CHECK(
          (movement_type IN ('OPENING_FLOAT', 'SALE_CASH_IN', 'PETTY_CASH_IN') AND amount_centavos > 0) OR
          (movement_type IN ('VOID_CASH_OUT', 'REFUND_CASH_OUT', 'PETTY_CASH_OUT') AND amount_centavos < 0)
        ),
        source_type TEXT NOT NULL CHECK(source_type IN (
          'SHIFT', 'SALE', 'VOID', 'REFUND', 'PETTY_CASH'
        )),
        source_id TEXT NOT NULL,
        authorized_by_user_id TEXT,
        authorized_by_role TEXT,
        reason TEXT,
        created_at TEXT NOT NULL
      )
    ''');

  static Future<void> _upgradePhaseFive(DatabaseExecutor database) async {
    for (final trigger in [
      'drawer_movements_no_update',
      'drawer_movements_no_delete',
      'drawer_movements_open_shift_only',
    ]) {
      await database.execute('DROP TRIGGER IF EXISTS $trigger');
    }
    for (final index in [
      'drawer_movements_shift_id_idx',
      'drawer_movements_single_opening_float_idx',
    ]) {
      await database.execute('DROP INDEX IF EXISTS $index');
    }
    await database.execute(
      'ALTER TABLE drawer_movements RENAME TO drawer_movements_v8',
    );
    await _createDrawerMovementsTable(database);
    await database.execute('''
      INSERT INTO drawer_movements (
        id, event_key, shift_id, movement_type, amount_centavos, source_type,
        source_id, authorized_by_user_id, authorized_by_role, reason, created_at
      )
      SELECT id, event_key, shift_id, movement_type, amount_centavos, source_type,
             source_id, authorized_by_user_id, authorized_by_role, reason, created_at
      FROM drawer_movements_v8
    ''');
    await database.execute('DROP TABLE drawer_movements_v8');
    await database.execute('''
      CREATE INDEX drawer_movements_shift_id_idx
      ON drawer_movements(shift_id)
    ''');
    await database.execute('''
      CREATE UNIQUE INDEX drawer_movements_single_opening_float_idx
      ON drawer_movements(shift_id) WHERE movement_type = 'OPENING_FLOAT'
    ''');
    await _createDrawerMovementGuards(database);
  }

  static const _saleAccountingColumns = <String, String>{
    'tax_regime': 'TEXT',
    'gross_centavos': 'INTEGER',
    'line_discount_centavos': 'INTEGER',
    'allocated_cart_discount_centavos': 'INTEGER',
    'sc_pwd_discount_centavos': 'INTEGER',
    'vat_exempt_centavos': 'INTEGER',
    'vat_amount_centavos': 'INTEGER',
    'net_centavos': 'INTEGER',
    'sc_pwd_id': 'TEXT',
    'sc_pwd_name': 'TEXT',
    'discount_authorized_by_user_id': 'TEXT',
    'discount_authorized_by_role': 'TEXT',
    'discount_reason': 'TEXT',
  };

  static Future<void> _createPhaseSixTables(DatabaseExecutor database) async {
    await database.execute('''
      CREATE TABLE IF NOT EXISTS offline_sales_queue (
        client_sale_id TEXT PRIMARY KEY,
        sale_json TEXT NOT NULL,
        created_at TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'pending',
        error TEXT,
        operation TEXT NOT NULL DEFAULT 'sale',
        server_synced_before_void INTEGER NOT NULL DEFAULT 0
      )
    ''');
    await database.execute('''
      CREATE TABLE IF NOT EXISTS receipts (
        client_sale_id TEXT PRIMARY KEY,
        receipt_json TEXT NOT NULL,
        created_at TEXT NOT NULL,
        synced INTEGER NOT NULL DEFAULT 0,
        reprint_count INTEGER NOT NULL DEFAULT 0,
        last_reprinted_at TEXT
      )
    ''');
    await _createStoreSettingsTable(database);
    final settingsColumns = (await database.rawQuery(
      'PRAGMA table_info(store_settings)',
    )).map((row) => row['name']).whereType<String>().toSet();
    const settingsColumnDefinitions = <String, String>{
      'allow_negative_stock': 'INTEGER',
      'require_pin_for_line_void': 'INTEGER',
      'vat_registered': 'INTEGER',
      'vat_rate': 'REAL',
      'tax_regime': 'TEXT',
    };
    for (final entry in settingsColumnDefinitions.entries) {
      if (!settingsColumns.contains(entry.key)) {
        await database.execute(
          'ALTER TABLE store_settings ADD COLUMN ${entry.key} ${entry.value}',
        );
      }
    }
    final storedSettings = await database.query(
      'store_settings',
      where: 'id = 1',
      limit: 1,
    );
    if (storedSettings.isNotEmpty) {
      final row = storedSettings.single;
      final settings = Map<String, dynamic>.from(
        jsonDecode(row['json']! as String) as Map,
      );
      final regime =
          '${settings['tax_regime'] ?? ((row['vat_registered'] == 1 || settings['vat_registered'] == true) ? 'VAT_REGISTERED' : 'NON_VAT')}';
      settings['tax_regime'] = regime;
      settings['vat_registered'] = regime == 'VAT_REGISTERED';
      settings.putIfAbsent('manual_discount_pin_threshold', () => 0.0);
      await database.update('store_settings', {
        'tax_regime': regime,
        'vat_registered': _nullableBool(settings['vat_registered']),
        'json': jsonEncode(settings),
      }, where: 'id = 1');
    }

    for (final table in ['receipts', 'offline_sales_queue']) {
      final columns = (await database.rawQuery('PRAGMA table_info($table)'))
          .map((row) => row['name'])
          .whereType<String>()
          .toSet();
      for (final entry in _saleAccountingColumns.entries) {
        if (!columns.contains(entry.key)) {
          await database.execute(
            'ALTER TABLE $table ADD COLUMN ${entry.key} ${entry.value}',
          );
        }
      }
    }

    await database.execute('''
      CREATE TABLE IF NOT EXISTS sale_payments (
        id TEXT PRIMARY KEY,
        sale_id TEXT NOT NULL,
        tender_method TEXT NOT NULL,
        tendered_centavos INTEGER NOT NULL CHECK(tendered_centavos >= 0),
        applied_centavos INTEGER NOT NULL CHECK(applied_centavos >= 0),
        change_centavos INTEGER NOT NULL CHECK(change_centavos >= 0),
        created_at TEXT NOT NULL
      )
    ''');
    await database.execute('''
      CREATE INDEX IF NOT EXISTS sale_payments_sale_id_idx
      ON sale_payments(sale_id)
    ''');
    await database.execute('''
      CREATE TABLE IF NOT EXISTS sale_items (
        id TEXT PRIMARY KEY,
        sale_id TEXT NOT NULL,
        line_index INTEGER NOT NULL CHECK(line_index >= 0),
        product_id TEXT,
        variant_id TEXT,
        gross_centavos INTEGER NOT NULL CHECK(gross_centavos >= 0),
        is_open_price INTEGER NOT NULL DEFAULT 0 CHECK(is_open_price IN (0, 1)),
        line_discount_centavos INTEGER NOT NULL DEFAULT 0 CHECK(line_discount_centavos >= 0),
        allocated_cart_discount_centavos INTEGER NOT NULL DEFAULT 0 CHECK(allocated_cart_discount_centavos >= 0),
        sc_pwd_discount_centavos INTEGER NOT NULL DEFAULT 0 CHECK(sc_pwd_discount_centavos >= 0),
        vat_exempt_centavos INTEGER NOT NULL DEFAULT 0 CHECK(vat_exempt_centavos >= 0),
        vat_amount_centavos INTEGER NOT NULL DEFAULT 0 CHECK(vat_amount_centavos >= 0),
        net_centavos INTEGER NOT NULL CHECK(net_centavos >= 0),
        unit_cost_centavos INTEGER CHECK(unit_cost_centavos IS NULL OR unit_cost_centavos >= 0),
        is_sc_pwd_eligible INTEGER NOT NULL DEFAULT 0 CHECK(is_sc_pwd_eligible IN (0, 1)),
        json TEXT NOT NULL,
        UNIQUE(sale_id, line_index)
      )
    ''');
    await database.execute('''
      CREATE INDEX IF NOT EXISTS sale_items_sale_id_idx ON sale_items(sale_id)
    ''');
    final saleItemColumns = (await database.rawQuery(
      'PRAGMA table_info(sale_items)',
    )).map((row) => row['name']).whereType<String>().toSet();
    if (!saleItemColumns.contains('is_open_price')) {
      await database.execute(
        'ALTER TABLE sale_items ADD COLUMN is_open_price INTEGER NOT NULL DEFAULT 0 CHECK(is_open_price IN (0, 1))',
      );
    }
    await _backfillSaleAccountingRecords(database);
  }

  static Future<void> _upgradePhaseSix(DatabaseExecutor database) =>
      _createPhaseSixTables(database);

  static Future<void> _createPhaseSevenTables(DatabaseExecutor database) async {
    if (!await _tableExists(database, 'sale_refund_items')) {
      await database.execute('''
        CREATE TABLE IF NOT EXISTS sale_refunds (
          id TEXT PRIMARY KEY,
          original_sale_id TEXT NOT NULL,
          refund_shift_id TEXT NOT NULL,
          total_refund_centavos INTEGER NOT NULL CHECK(total_refund_centavos > 0),
          reason TEXT NOT NULL,
          authorized_by_user_id TEXT NOT NULL,
          authorized_by_role TEXT NOT NULL,
          created_at TEXT NOT NULL
        )
      ''');
      await database.execute('''
        CREATE TABLE IF NOT EXISTS sale_refund_items (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          refund_id TEXT NOT NULL REFERENCES sale_refunds(id),
          sale_item_id TEXT NOT NULL,
          product_id TEXT NOT NULL,
          variant_id TEXT,
          quantity REAL NOT NULL CHECK(quantity > 0),
          refund_amount_centavos INTEGER NOT NULL CHECK(refund_amount_centavos > 0),
          stock_disposition TEXT NOT NULL CHECK(stock_disposition IN ('RESTOCK', 'DAMAGED'))
        )
      ''');
      await database.execute('''
        CREATE TABLE IF NOT EXISTS refund_settlements (
          id TEXT PRIMARY KEY,
          refund_id TEXT NOT NULL REFERENCES sale_refunds(id),
          refund_method TEXT NOT NULL,
          amount_centavos INTEGER NOT NULL CHECK(amount_centavos > 0),
          settlement_state TEXT NOT NULL CHECK(settlement_state IN ('PENDING', 'CONFIRMED')),
          confirmed_at TEXT,
          created_at TEXT NOT NULL
        )
      ''');
    }
    await database.execute('''
      CREATE TABLE IF NOT EXISTS parked_orders (
        id TEXT PRIMARY KEY,
        label TEXT NOT NULL,
        note TEXT,
        cart_payload_json TEXT NOT NULL,
        item_count INTEGER NOT NULL CHECK(item_count > 0),
        subtotal_centavos INTEGER NOT NULL CHECK(subtotal_centavos >= 0),
        created_by_user_id TEXT,
        created_by_role TEXT,
        created_at TEXT NOT NULL
      )
    ''');
    await database.execute('''
      CREATE INDEX IF NOT EXISTS parked_orders_created_at_idx
      ON parked_orders(created_at)
    ''');

    final saleItemColumns = (await database.rawQuery(
      'PRAGMA table_info(sale_items)',
    )).map((row) => row['name']).whereType<String>().toSet();
    if (!saleItemColumns.contains('is_open_price')) {
      await database.execute(
        'ALTER TABLE sale_items ADD COLUMN is_open_price INTEGER NOT NULL DEFAULT 0 CHECK(is_open_price IN (0, 1))',
      );
    }

    final refundItemColumns = await database.rawQuery(
      'PRAGMA table_info(sale_refund_items)',
    );
    final refundColumnNames = refundItemColumns
        .map((row) => row['name'])
        .whereType<String>()
        .toSet();
    final productIdColumn = refundItemColumns.where(
      (row) => row['name'] == 'product_id',
    );
    final productIdIsRequired =
        productIdColumn.isNotEmpty && productIdColumn.first['notnull'] == 1;
    if (productIdIsRequired) {
      await database.execute('''
        CREATE TABLE sale_refund_items_v11 (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          refund_id TEXT NOT NULL REFERENCES sale_refunds(id),
          sale_item_id TEXT NOT NULL,
          product_id TEXT,
          variant_id TEXT,
          quantity REAL NOT NULL CHECK(quantity > 0),
          refund_amount_centavos INTEGER NOT NULL CHECK(refund_amount_centavos > 0),
          stock_disposition TEXT NOT NULL CHECK(stock_disposition IN ('RESTOCK', 'DAMAGED')),
          is_open_price INTEGER NOT NULL DEFAULT 0 CHECK(is_open_price IN (0, 1))
        )
      ''');
      await database.execute('''
        INSERT INTO sale_refund_items_v11 (
          id, refund_id, sale_item_id, product_id, variant_id, quantity,
          refund_amount_centavos, stock_disposition, is_open_price
        )
        SELECT id, refund_id, sale_item_id, product_id, variant_id, quantity,
               refund_amount_centavos, stock_disposition, 0
        FROM sale_refund_items
      ''');
      await database.execute('DROP TABLE sale_refund_items');
      await database.execute(
        'ALTER TABLE sale_refund_items_v11 RENAME TO sale_refund_items',
      );
    } else if (!refundColumnNames.contains('is_open_price')) {
      await database.execute(
        'ALTER TABLE sale_refund_items ADD COLUMN is_open_price INTEGER NOT NULL DEFAULT 0 CHECK(is_open_price IN (0, 1))',
      );
    }
    await database.execute('''
      CREATE INDEX IF NOT EXISTS sale_refund_items_refund_id_idx
      ON sale_refund_items(refund_id)
    ''');
    await database.execute('''
      CREATE INDEX IF NOT EXISTS sale_refund_items_sale_item_id_idx
      ON sale_refund_items(sale_item_id)
    ''');
  }

  static Future<void> _upgradePhaseSeven(DatabaseExecutor database) =>
      _createPhaseSevenTables(database);

  static Future<void> _createPhaseEightTables(DatabaseExecutor database) async {
    await database.execute('''
      CREATE TABLE IF NOT EXISTS customers (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        phone TEXT,
        member_code TEXT,
        points_balance INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
    await database.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS customers_phone_unique_idx
      ON customers(phone) WHERE phone IS NOT NULL AND TRIM(phone) != ''
    ''');
    await database.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS customers_member_code_unique_idx
      ON customers(member_code)
      WHERE member_code IS NOT NULL AND TRIM(member_code) != ''
    ''');
    await database.execute('''
      CREATE TABLE IF NOT EXISTS loyalty_transactions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        event_key TEXT NOT NULL UNIQUE,
        customer_id TEXT NOT NULL REFERENCES customers(id),
        sale_id TEXT,
        refund_id TEXT,
        transaction_type TEXT NOT NULL CHECK(transaction_type IN (
          'EARN', 'REDEEM', 'VOID_REVERSAL', 'REFUND_CLAWBACK', 'MANUAL_ADJUST'
        )),
        points_delta INTEGER NOT NULL CHECK(points_delta != 0),
        balance_after INTEGER NOT NULL,
        authorized_by_user_id TEXT,
        authorized_by_role TEXT,
        reason TEXT,
        created_at TEXT NOT NULL
      )
    ''');
    await database.execute('''
      CREATE INDEX IF NOT EXISTS loyalty_transactions_customer_idx
      ON loyalty_transactions(customer_id, id)
    ''');
    await database.execute('''
      CREATE INDEX IF NOT EXISTS loyalty_transactions_sale_idx
      ON loyalty_transactions(sale_id)
    ''');
    await database.execute('''
      CREATE INDEX IF NOT EXISTS loyalty_transactions_refund_idx
      ON loyalty_transactions(refund_id)
    ''');
    await database.execute('''
      CREATE TRIGGER IF NOT EXISTS loyalty_transactions_no_update
      BEFORE UPDATE ON loyalty_transactions
      BEGIN
        SELECT RAISE(ABORT, 'Loyalty transactions are append-only.');
      END
    ''');
    await database.execute('''
      CREATE TRIGGER IF NOT EXISTS loyalty_transactions_no_delete
      BEFORE DELETE ON loyalty_transactions
      BEGIN
        SELECT RAISE(ABORT, 'Loyalty transactions are append-only.');
      END
    ''');
    await _createLoyaltyPointSyncTable(database);

    if (await _tableExists(database, 'products')) {
      final productColumns = (await database.rawQuery(
        'PRAGMA table_info(products)',
      )).map((row) => row['name']).whereType<String>().toSet();
      if (!productColumns.contains('cost_price_centavos')) {
        await database.execute(
          'ALTER TABLE products ADD COLUMN cost_price_centavos INTEGER CHECK(cost_price_centavos IS NULL OR cost_price_centavos >= 0)',
        );
      }
      if (!productColumns.contains('reorder_level')) {
        await database.execute(
          'ALTER TABLE products ADD COLUMN reorder_level REAL CHECK(reorder_level IS NULL OR reorder_level >= 0)',
        );
      }
      final productRows = await database.query(
        'products',
        columns: ['id', 'json'],
      );
      for (final row in productRows) {
        final product = jsonDecode(row['json']! as String);
        if (product is! Map) continue;
        final cost = product['cost_price'];
        final costCentavos = cost is num && cost > 0
            ? (cost * 100).round()
            : null;
        final reorder = product['reorder_level'];
        final normalizedReorder = reorder is num && reorder >= 0
            ? reorder
            : null;
        product['cost_price'] = costCentavos == null
            ? null
            : costCentavos / 100;
        product['reorder_level'] = normalizedReorder;
        await database.update(
          'products',
          {
            'cost_price_centavos': costCentavos,
            'reorder_level': normalizedReorder,
            'json': jsonEncode(product),
          },
          where: 'id = ?',
          whereArgs: [row['id']],
        );
      }
    }

    if (await _tableExists(database, 'sale_items')) {
      final saleItemColumns = (await database.rawQuery(
        'PRAGMA table_info(sale_items)',
      )).map((row) => row['name']).whereType<String>().toSet();
      if (!saleItemColumns.contains('unit_cost_centavos')) {
        await database.execute(
          'ALTER TABLE sale_items ADD COLUMN unit_cost_centavos INTEGER CHECK(unit_cost_centavos IS NULL OR unit_cost_centavos >= 0)',
        );
      }
      final saleItems = await database.query(
        'sale_items',
        columns: ['id', 'json'],
      );
      for (final row in saleItems) {
        final item = jsonDecode(row['json']! as String);
        if (item is! Map) continue;
        final unitCost = item['unit_cost'];
        if (unitCost is num && unitCost > 0) {
          await database.update(
            'sale_items',
            {'unit_cost_centavos': (unitCost * 100).round()},
            where: 'id = ?',
            whereArgs: [row['id']],
          );
        }
      }
    }
  }

  static Future<void> _upgradePhaseEight(DatabaseExecutor database) =>
      _createPhaseEightTables(database);

  static Future<void> _createPhaseNineTables(DatabaseExecutor database) async {
    final productColumns = await database.rawQuery(
      'PRAGMA table_info(products)',
    );
    if (productColumns.isNotEmpty &&
        !productColumns.any((column) => column['name'] == 'image_blob')) {
      await database.execute('ALTER TABLE products ADD COLUMN image_blob BLOB');
    }

    await _createStoreSettingsTable(database);
    final storeColumns = await database.rawQuery(
      'PRAGMA table_info(store_settings)',
    );
    final existing = storeColumns.map((column) => column['name']).toSet();
    const additions = <String, String>{
      'store_logo_blob': 'BLOB',
      'gcash_qr_blob': 'BLOB',
      'maya_qr_blob': 'BLOB',
      'pos_view_mode': "TEXT NOT NULL DEFAULT 'TOUCH_TILE'",
      'theme_seed_key': "TEXT NOT NULL DEFAULT 'EMERALD'",
      'show_product_images': 'INTEGER NOT NULL DEFAULT 1',
    };
    for (final entry in additions.entries) {
      if (!existing.contains(entry.key)) {
        await database.execute(
          'ALTER TABLE store_settings ADD COLUMN ${entry.key} ${entry.value}',
        );
      }
    }
  }

  static Future<void> _upgradePhaseNine(DatabaseExecutor database) =>
      _createPhaseNineTables(database);

  static Future<void> _createPhaseTenTables(DatabaseExecutor database) async {
    await _createStoreSettingsTable(database);
    final columns = await database.rawQuery(
      'PRAGMA table_info(store_settings)',
    );
    final existing = columns.map((column) => column['name']).toSet();
    const additions = <String, String>{
      'printer_enabled': 'INTEGER NOT NULL DEFAULT 0',
      'printer_transport': "TEXT NOT NULL DEFAULT 'NONE'",
      'printer_target': 'TEXT',
      'printer_paper_mm': 'INTEGER NOT NULL DEFAULT 58',
      'open_drawer_on_cash': 'INTEGER NOT NULL DEFAULT 0',
      'drawer_kick_pin': 'INTEGER NOT NULL DEFAULT 2',
      'receipt_footer_text':
          "TEXT NOT NULL DEFAULT 'Thank you for your purchase!'",
    };
    for (final entry in additions.entries) {
      if (!existing.contains(entry.key)) {
        await database.execute(
          'ALTER TABLE store_settings ADD COLUMN ${entry.key} ${entry.value}',
        );
      }
    }
  }

  static Future<void> _upgradePhaseTen(DatabaseExecutor database) =>
      _createPhaseTenTables(database);

  static Future<void> _createPhaseElevenTables(
    DatabaseExecutor database,
  ) async {
    await database.execute('''
      CREATE TABLE IF NOT EXISTS app_store_identity (
        id INTEGER PRIMARY KEY CHECK(id = 1),
        store_uuid TEXT NOT NULL UNIQUE,
        license_token TEXT,
        last_seen_utc TEXT
      )
    ''');
    await database.execute('''
      CREATE TRIGGER IF NOT EXISTS app_store_identity_store_uuid_update_guard
      BEFORE UPDATE OF store_uuid ON app_store_identity
      BEGIN
        SELECT CASE WHEN OLD.store_uuid != NEW.store_uuid
          THEN RAISE(ABORT, 'store_uuid is immutable')
        END;
      END
    ''');
    await database.execute('''
      CREATE TRIGGER IF NOT EXISTS app_store_identity_delete_guard
      BEFORE DELETE ON app_store_identity
      BEGIN
        SELECT RAISE(ABORT, 'Store identity cannot be deleted');
      END
    ''');
    await database.execute('''
      CREATE TRIGGER IF NOT EXISTS app_store_identity_insert_guard
      BEFORE INSERT ON app_store_identity
      WHEN EXISTS (SELECT 1 FROM app_store_identity WHERE id = 1)
      BEGIN
        SELECT RAISE(ABORT, 'Store identity already exists');
      END
    ''');
    final rows = await database.query(
      'app_store_identity',
      where: 'id = 1',
      limit: 1,
    );
    if (rows.isEmpty) {
      await database.insert('app_store_identity', {
        'id': 1,
        'store_uuid': _generateSecureUuidV4(),
        'license_token': null,
        'last_seen_utc': null,
      });
    }
  }

  static Future<void> _upgradePhaseEleven(DatabaseExecutor database) =>
      _createPhaseElevenTables(database);

  static Future<void> _upgradePhaseTwelve(DatabaseExecutor database) async {
    if (!await _tableExists(database, 'categories')) return;
    final columns = await database.rawQuery('PRAGMA table_info(categories)');
    if (columns.any((column) => column['name'] == 'color')) return;
    await database.execute('ALTER TABLE categories ADD COLUMN color TEXT');
    final rows = await database.query('categories', columns: ['id', 'json']);
    for (final row in rows) {
      final decoded = jsonDecode(row['json']! as String);
      if (decoded is! Map) continue;
      final category = Map<String, dynamic>.from(decoded);
      final color = category['color'];
      await database.update(
        'categories',
        {
          'color': color is String && color.trim().isNotEmpty
              ? color.trim()
              : null,
        },
        where: 'id = ?',
        whereArgs: [row['id']],
      );
    }
  }

  static Future<void> _createLoyaltyPointSyncTable(
    DatabaseExecutor database,
  ) async {
    await database.execute('''
      CREATE TABLE IF NOT EXISTS loyalty_transaction_sync (
        event_key TEXT PRIMARY KEY REFERENCES loyalty_transactions(event_key),
        status TEXT NOT NULL DEFAULT 'pending'
          CHECK(status IN ('pending', 'synced'))
      )
    ''');
    await database.execute('''
      INSERT OR IGNORE INTO loyalty_transaction_sync (event_key, status)
      SELECT event_key, 'pending' FROM loyalty_transactions
    ''');
    await database.execute('''
      CREATE TRIGGER IF NOT EXISTS loyalty_transactions_queue_sync
      AFTER INSERT ON loyalty_transactions
      BEGIN
        INSERT OR IGNORE INTO loyalty_transaction_sync (event_key, status)
        VALUES (NEW.event_key, 'pending');
      END
    ''');
  }

  static String _generateSecureUuidV4() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    String hex(int start, int end) => bytes
        .sublist(start, end)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
  }

  static Future<void> _backfillSaleAccountingRecords(
    DatabaseExecutor database,
  ) async {
    for (final table in ['receipts', 'offline_sales_queue']) {
      final jsonColumn = table == 'receipts' ? 'receipt_json' : 'sale_json';
      final rows = await database.query(
        table,
        columns: ['client_sale_id', jsonColumn, 'created_at'],
      );
      for (final row in rows) {
        final saleId = '${row['client_sale_id']}';
        final decoded = jsonDecode(row[jsonColumn]! as String);
        if (decoded is! Map) continue;
        final root = Map<String, dynamic>.from(decoded);
        final saleValue = root['sale'];
        final sale = saleValue is Map
            ? Map<String, dynamic>.from(saleValue)
            : root;
        final createdAt =
            '${sale['sold_at'] ?? row['created_at'] ?? DateTime.now().toUtc().toIso8601String()}';
        final payments = sale['payments'];
        final paymentRows = payments is List && payments.isNotEmpty
            ? payments
            : [
                {
                  'uuid': 'legacy:$saleId:0',
                  'method':
                      sale['payment_method'] ?? sale['tender_method'] ?? 'cash',
                  'amount_tendered':
                      sale['amount_tendered'] ??
                      sale['cash_received'] ??
                      sale['grand_total'] ??
                      0,
                  'change_amount': sale['change_amount'] ?? sale['change'] ?? 0,
                  'amount': sale['grand_total'] ?? 0,
                },
              ];
        if (paymentRows.isNotEmpty) {
          for (var index = 0; index < paymentRows.length; index++) {
            final rawPayment = paymentRows[index];
            if (rawPayment is! Map) continue;
            final payment = Map<String, dynamic>.from(rawPayment);
            final method =
                '${payment['method'] ?? payment['tender_method'] ?? 'cash'}'
                    .toUpperCase();
            final paymentId =
                '${payment['payment_id'] ?? payment['uuid'] ?? 'legacy:$saleId:$index'}';
            final tendered = _integerOrCents(
              payment['tendered_centavos'],
              payment['amount_tendered'] ?? payment['amount'] ?? 0,
            );
            final change = _integerOrCents(
              payment['change_centavos'],
              payment['change_amount'] ?? 0,
            );
            final applied = payment['applied_centavos'] == null
                ? (method == 'CASH'
                      ? max(0, tendered - change).toInt()
                      : _moneyToCents(payment['amount'] ?? 0))
                : _integerOrCents(payment['applied_centavos'], 0);
            await database.insert('sale_payments', {
              'id': paymentId,
              'sale_id': saleId,
              'tender_method': method,
              'tendered_centavos': tendered,
              'applied_centavos': applied,
              'change_centavos': change,
              'created_at': '${payment['paid_at'] ?? createdAt}',
            }, conflictAlgorithm: ConflictAlgorithm.ignore);
          }
        }

        final items = sale['sale_items'];
        if (items is List) {
          for (var index = 0; index < items.length; index++) {
            final rawItem = items[index];
            if (rawItem is! Map) continue;
            final item = Map<String, dynamic>.from(rawItem);
            final gross = _integerOrCents(
              item['gross_centavos'],
              item['line_total'] ?? item['total'],
            );
            final lineDiscount = _integerOrCents(
              item['line_discount_centavos'],
              0,
            );
            final allocatedDiscount = _integerOrCents(
              item['allocated_cart_discount_centavos'],
              0,
            );
            final vatExempt = _integerOrCents(item['vat_exempt_centavos'], 0);
            final vat = _integerOrCents(item['vat_amount_centavos'], 0);
            final net = _integerOrCents(
              item['net_centavos'],
              max(0, gross - lineDiscount - allocatedDiscount),
            );
            final itemId = '${item['uuid'] ?? item['id'] ?? 'legacy:$index'}';
            await database.insert('sale_items', {
              'id': '$saleId:$itemId',
              'sale_id': saleId,
              'line_index': index,
              'product_id': item['product_id']?.toString(),
              'variant_id': (item['product_variant_id'] ?? item['variant_id'])
                  ?.toString(),
              'gross_centavos': gross,
              'is_open_price': item['is_open_price'] == true ? 1 : 0,
              'line_discount_centavos': lineDiscount,
              'allocated_cart_discount_centavos': allocatedDiscount,
              'sc_pwd_discount_centavos': _integerOrCents(
                item['sc_pwd_discount_centavos'],
                0,
              ),
              'vat_exempt_centavos': vatExempt,
              'vat_amount_centavos': vat,
              'net_centavos': net,
              'is_sc_pwd_eligible': item['is_sc_pwd_eligible'] == true ? 1 : 0,
              'json': jsonEncode(item),
            }, conflictAlgorithm: ConflictAlgorithm.ignore);
          }
        }

        final taxSnapshot = root['tax_snapshot'] is Map
            ? Map<String, dynamic>.from(root['tax_snapshot'] as Map)
            : <String, dynamic>{};
        final taxRegime =
            '${sale['tax_regime'] ?? root['tax_regime'] ?? (taxSnapshot['non_vat'] == true ? 'NON_VAT' : 'VAT_REGISTERED')}';
        final totalGross = _integerOrCents(
          sale['gross_centavos'] ?? root['gross_centavos'],
          sale['subtotal'] ?? root['subtotal'] ?? 0,
        );
        final values = <String, Object?>{
          'tax_regime': taxRegime,
          'gross_centavos': totalGross,
          'line_discount_centavos': _integerOrCents(
            sale['line_discount_centavos'] ?? root['line_discount_centavos'],
            0,
          ),
          'sc_pwd_discount_centavos': _integerOrCents(
            sale['sc_pwd_discount_centavos'] ??
                root['sc_pwd_discount_centavos'],
            0,
          ),
          'allocated_cart_discount_centavos': _integerOrCents(
            sale['allocated_cart_discount_centavos'] ??
                root['allocated_cart_discount_centavos'],
            0,
          ),
          'vat_exempt_centavos': _integerOrCents(
            sale['vat_exempt_centavos'] ??
                root['vat_exempt_centavos'] ??
                taxSnapshot['vat_exempt_sales_total'],
            0,
          ),
          'vat_amount_centavos': _integerOrCents(
            sale['vat_amount_centavos'] ??
                root['vat_amount_centavos'] ??
                taxSnapshot['vat_amount'],
            0,
          ),
          'net_centavos': _integerOrCents(
            sale['net_centavos'] ?? root['net_centavos'],
            sale['grand_total'] ?? root['grand_total'] ?? 0,
          ),
          'sc_pwd_id': sale['sc_pwd_id'] ?? root['sc_pwd_id'],
          'sc_pwd_name': sale['sc_pwd_name'] ?? root['sc_pwd_name'],
          'discount_authorized_by_user_id':
              sale['discount_authorized_by_user_id'] ??
              root['discount_authorized_by_user_id'],
          'discount_authorized_by_role':
              sale['discount_authorized_by_role'] ??
              root['discount_authorized_by_role'],
          'discount_reason': sale['discount_reason'] ?? root['discount_reason'],
        };
        await database.update(
          table,
          values,
          where: 'client_sale_id = ?',
          whereArgs: [saleId],
        );
      }
    }
  }

  static int _integerOrCents(dynamic centavos, dynamic pesosFallback) {
    if (centavos is num) return centavos.toInt();
    if (centavos != null) {
      final value = int.tryParse('$centavos');
      if (value != null) return value;
    }
    return _moneyToCents(pesosFallback);
  }

  static Future<void> _backfillSaleDrawerMovements(
    DatabaseExecutor database,
  ) async {
    if (!await _tableExists(database, 'receipts')) return;
    final receipts = await database.query(
      'receipts',
      columns: ['client_sale_id', 'shift_id', 'receipt_json', 'created_at'],
    );
    for (final row in receipts) {
      final shiftId = row['shift_id'] as String?;
      if (shiftId == null || shiftId.isEmpty) continue;
      final knownShift = await database.query(
        'shifts',
        columns: ['shift_id'],
        where: 'shift_id = ?',
        whereArgs: [shiftId],
        limit: 1,
      );
      if (knownShift.isEmpty) continue;
      final decoded = jsonDecode(row['receipt_json']! as String);
      if (decoded is! Map) continue;
      final root = Map<String, dynamic>.from(decoded);
      final rawSale = root['sale'];
      final sale = rawSale is Map ? Map<String, dynamic>.from(rawSale) : root;
      final status = '${sale['status'] ?? root['status'] ?? ''}'.toLowerCase();
      if (status != 'completed' && status != 'voided') continue;
      final payments = sale['payments'];
      if (payments is! List) continue;
      for (var index = 0; index < payments.length; index++) {
        final rawPayment = payments[index];
        if (rawPayment is! Map ||
            '${rawPayment['method'] ?? ''}'.toLowerCase() != 'cash') {
          continue;
        }
        final payment = Map<String, dynamic>.from(rawPayment);
        final tendered = _moneyToCents(
          payment['amount_tendered'] ?? payment['amount'] ?? 0,
        );
        final change = _moneyToCents(payment['change_amount'] ?? 0);
        final amount = tendered - change;
        if (amount <= 0) continue;
        final saleId =
            '${row['client_sale_id'] ?? sale['client_sale_id'] ?? ''}';
        final paymentId =
            '${payment['payment_id'] ?? payment['uuid'] ?? 'legacy-$index'}';
        final timestamp =
            '${payment['paid_at'] ?? sale['sold_at'] ?? row['created_at'] ?? DateTime.now().toUtc().toIso8601String()}';
        await database.insert('drawer_movements', {
          'event_key': 'sale:$saleId:payment:$paymentId:cash_in',
          'shift_id': shiftId,
          'movement_type': 'SALE_CASH_IN',
          'amount_centavos': amount,
          'source_type': 'SALE',
          'source_id': saleId,
          'created_at': timestamp,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
        if (status == 'voided') {
          final voidedAt =
              '${sale['voided_at'] ?? root['voided_at'] ?? timestamp}';
          await database.insert('drawer_movements', {
            'event_key': 'void:$saleId:payment:$paymentId:cash_out',
            'shift_id': shiftId,
            'movement_type': 'VOID_CASH_OUT',
            'amount_centavos': -amount,
            'source_type': 'VOID',
            'source_id': saleId,
            'authorized_by_user_id':
                '${sale['authorized_by_user_id'] ?? sale['voided_by_user_id'] ?? ''}',
            'authorized_by_role':
                '${sale['authorized_by_role'] ?? sale['voided_by_user_role'] ?? ''}',
            'reason': sale['void_reason'] ?? root['void_reason'],
            'created_at': voidedAt,
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
        }
      }
    }
  }

  static Future<void> _upgradePhaseFour(DatabaseExecutor database) =>
      _createPhaseFourTables(database);

  static Future<void> _createPhaseFourGuards(DatabaseExecutor database) async {
    await database.execute('''
      CREATE TRIGGER IF NOT EXISTS sale_refunds_open_shift_insert
      BEFORE INSERT ON sale_refunds
      WHEN NOT EXISTS (
        SELECT 1 FROM shifts
        WHERE shift_id = NEW.refund_shift_id AND status = 'OPEN'
      )
      BEGIN
        SELECT RAISE(ABORT, 'Refunds require an open refund shift.');
      END
    ''');
    await _createDrawerMovementGuards(database);
    for (final table in ['sale_refunds', 'sale_refund_items']) {
      await database.execute('''
        CREATE TRIGGER IF NOT EXISTS ${table}_no_update
        BEFORE UPDATE ON $table
        BEGIN
          SELECT RAISE(ABORT, 'Refund records are append-only.');
        END
      ''');
      await database.execute('''
        CREATE TRIGGER IF NOT EXISTS ${table}_no_delete
        BEFORE DELETE ON $table
        BEGIN
          SELECT RAISE(ABORT, 'Refund records are append-only.');
        END
      ''');
    }
    await database.execute('''
      CREATE TRIGGER IF NOT EXISTS refund_settlements_valid_transition
      BEFORE UPDATE ON refund_settlements
      WHEN OLD.settlement_state != 'PENDING' OR
           NEW.settlement_state != 'CONFIRMED' OR
           NEW.id != OLD.id OR NEW.refund_id != OLD.refund_id OR
           NEW.refund_method != OLD.refund_method OR
           NEW.amount_centavos != OLD.amount_centavos OR
           NEW.created_at != OLD.created_at OR
           NEW.confirmed_at IS NULL
      BEGIN
        SELECT RAISE(ABORT, 'Refund settlements only transition from PENDING to CONFIRMED.');
      END
    ''');
    await database.execute('''
      CREATE TRIGGER IF NOT EXISTS refund_settlements_no_delete
      BEFORE DELETE ON refund_settlements
      BEGIN
        SELECT RAISE(ABORT, 'Refund settlements cannot be deleted.');
      END
    ''');
  }

  static Future<void> _createDrawerMovementGuards(
    DatabaseExecutor database,
  ) async {
    await database.execute('''
      CREATE TRIGGER IF NOT EXISTS drawer_movements_no_update
      BEFORE UPDATE ON drawer_movements
      BEGIN
        SELECT RAISE(ABORT, 'Drawer movements are append-only.');
      END
    ''');
    await database.execute('''
      CREATE TRIGGER IF NOT EXISTS drawer_movements_no_delete
      BEFORE DELETE ON drawer_movements
      BEGIN
        SELECT RAISE(ABORT, 'Drawer movements are append-only.');
      END
    ''');
    await database.execute('''
      CREATE TRIGGER IF NOT EXISTS drawer_movements_open_shift_only
      BEFORE INSERT ON drawer_movements
      WHEN NOT EXISTS (
        SELECT 1 FROM shifts WHERE shift_id = NEW.shift_id AND status = 'OPEN'
      )
      BEGIN
        SELECT RAISE(ABORT, 'Drawer movements require an open shift.');
      END
    ''');
  }

  static Future<void> _migrateLegacyShiftRecords(
    DatabaseExecutor database,
  ) async {
    final known = <String, Map<String, dynamic>>{};
    final currentRows = await _tableExists(database, 'current_shift')
        ? await database.query(
            'current_shift',
            columns: ['json'],
            where: 'id = 1',
            limit: 1,
          )
        : <Map<String, Object?>>[];
    if (currentRows.isNotEmpty && currentRows.first['json'] is String) {
      final decoded = jsonDecode(currentRows.first['json']! as String);
      if (decoded is Map) {
        final shift = Map<String, dynamic>.from(decoded);
        final id = '${shift['uuid'] ?? ''}';
        if (id.isNotEmpty) known[id] = shift;
      }
    }
    final businessDayRows = await _tableExists(database, 'business_day')
        ? await database.query(
            'business_day',
            columns: ['json'],
            where: 'id = 1',
            limit: 1,
          )
        : <Map<String, Object?>>[];
    if (businessDayRows.isNotEmpty && businessDayRows.first['json'] is String) {
      final decoded = jsonDecode(businessDayRows.first['json']! as String);
      final closed = decoded is Map ? decoded['closed_shifts'] : null;
      if (closed is List) {
        for (final value in closed.whereType<Map>()) {
          final shift = Map<String, dynamic>.from(value);
          final id = '${shift['uuid'] ?? ''}';
          if (id.isNotEmpty) known[id] = shift;
        }
      }
    }
    for (final entry in known.entries) {
      final shift = entry.value;
      final closed = '${shift['status'] ?? ''}'.toLowerCase() == 'closed';
      final opening = _moneyToCents(
        shift['opening_float'] ?? shift['opening_cash'] ?? 0,
      );
      final zSnapshot = closed
          ? jsonEncode(shift['z_snapshot'] ?? shift)
          : null;
      await database.insert('shifts', {
        'shift_id': entry.key,
        'status': closed ? 'CLOSED' : 'OPEN',
        'opening_float_cents': opening,
        'opening_float_event_key': 'shift:${entry.key}:opening_float',
        'opened_at': shift['opened_at'] ?? shift['started_at'],
        'opened_by_user_id': '${shift['cashier_id'] ?? ''}',
        'opened_by_role': shift['cashier_role'],
        'closed_at': shift['closed_at'],
        'closed_by_user_id': shift['closed_by_user_id']?.toString(),
        'closed_by_role': shift['closed_by_role'],
        'z_snapshot_json': zSnapshot,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
    await database.execute(
      'CREATE INDEX IF NOT EXISTS receipts_shift_id_idx ON receipts(shift_id)',
    );
    await database.execute(
      'CREATE INDEX IF NOT EXISTS offline_sales_queue_shift_id_idx ON offline_sales_queue(shift_id)',
    );
    final shiftIds = known.keys.toSet();
    if (shiftIds.isEmpty) return;
    for (final table in ['receipts', 'offline_sales_queue']) {
      if (!await _tableExists(database, table)) continue;
      final jsonColumn = table == 'receipts' ? 'receipt_json' : 'sale_json';
      final rows = await database.query(
        table,
        columns: ['client_sale_id', jsonColumn],
      );
      for (final row in rows) {
        final value = jsonDecode(row[jsonColumn]! as String);
        if (value is! Map) continue;
        final saleValue = value['sale'];
        final sale = saleValue is Map ? saleValue : value;
        final candidate =
            '${sale['shift_id'] ?? sale['shift_uuid'] ?? value['shift_id'] ?? value['shift_uuid'] ?? ''}';
        if (shiftIds.contains(candidate)) {
          await database.update(
            table,
            {'shift_id': candidate},
            where: 'client_sale_id = ?',
            whereArgs: [row['client_sale_id']],
          );
        }
      }
    }
  }

  static Future<bool> _tableExists(
    DatabaseExecutor database,
    String table,
  ) async => (await database.rawQuery(
    "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
    [table],
  )).isNotEmpty;

  static Future<void> _createPhaseThreeGuards(DatabaseExecutor database) async {
    await database.execute('''
      CREATE TRIGGER IF NOT EXISTS shifts_insert_snapshot_consistency
      BEFORE INSERT ON shifts
      WHEN (NEW.status = 'CLOSED' AND NEW.z_snapshot_json IS NULL) OR
           (NEW.status = 'OPEN' AND NEW.z_snapshot_json IS NOT NULL)
      BEGIN
        SELECT RAISE(ABORT, 'Closed shifts require a frozen snapshot.');
      END
    ''');
    await database.execute('''
      CREATE TRIGGER IF NOT EXISTS shifts_closed_immutable
      BEFORE UPDATE ON shifts
      WHEN OLD.status = 'CLOSED' AND (
        NEW.shift_id != OLD.shift_id OR
        NEW.status != OLD.status OR
        NEW.opening_float_cents != OLD.opening_float_cents OR
        NEW.opening_float_event_key != OLD.opening_float_event_key OR
        NEW.closed_at IS NOT OLD.closed_at OR
        NEW.closed_by_user_id IS NOT OLD.closed_by_user_id OR
        NEW.closed_by_role IS NOT OLD.closed_by_role OR
        NEW.z_snapshot_json IS NOT OLD.z_snapshot_json
      )
      BEGIN
        SELECT RAISE(ABORT, 'Closed shift snapshot and opening float are immutable.');
      END
    ''');
    await database.execute('''
      CREATE TRIGGER IF NOT EXISTS shifts_close_requires_snapshot
      BEFORE UPDATE OF status ON shifts
      WHEN NEW.status = 'CLOSED' AND NEW.z_snapshot_json IS NULL
      BEGIN
        SELECT RAISE(ABORT, 'Closing a shift requires a frozen Z snapshot.');
      END
    ''');
    await database.execute('''
      CREATE TRIGGER IF NOT EXISTS shifts_snapshot_only_on_close
      BEFORE UPDATE OF z_snapshot_json ON shifts
      WHEN NEW.z_snapshot_json IS NOT NULL AND NEW.status != 'CLOSED'
      BEGIN
        SELECT RAISE(ABORT, 'Z snapshot can only be written while closing a shift.');
      END
    ''');
    await database.execute('''
      CREATE TRIGGER IF NOT EXISTS shifts_opening_float_immutable
      BEFORE UPDATE OF opening_float_cents, opening_float_event_key ON shifts
      WHEN NEW.opening_float_cents != OLD.opening_float_cents OR
           NEW.opening_float_event_key != OLD.opening_float_event_key
      BEGIN
        SELECT RAISE(ABORT, 'Opening float can only be recorded once.');
      END
    ''');
    await database.execute('''
      CREATE TRIGGER IF NOT EXISTS shifts_closed_no_delete
      BEFORE DELETE ON shifts
      BEGIN
        SELECT RAISE(ABORT, 'Shift audit records cannot be deleted.');
      END
    ''');
    for (final table in ['receipts', 'offline_sales_queue']) {
      await database.execute('''
        CREATE TRIGGER IF NOT EXISTS ${table}_shift_guard_insert
        BEFORE INSERT ON $table
        WHEN NEW.shift_id IS NULL OR NOT EXISTS (
          SELECT 1 FROM shifts WHERE shift_id = NEW.shift_id AND status = 'OPEN'
        )
        BEGIN
          SELECT RAISE(ABORT, 'New sales require an open shift.');
        END
      ''');
      await database.execute('''
        CREATE TRIGGER IF NOT EXISTS ${table}_shift_guard_update
        BEFORE UPDATE OF shift_id ON $table
        WHEN NEW.shift_id IS NULL OR NOT EXISTS (
          SELECT 1 FROM shifts WHERE shift_id = NEW.shift_id AND status = 'OPEN'
        )
        BEGIN
          SELECT RAISE(ABORT, 'Sales can only be bound to an open shift.');
        END
      ''');
    }
  }

  Future<Map<String, dynamic>?> localStoreProfile() async {
    final rows = await db.query('local_profile', where: 'id = 1', limit: 1);
    if (rows.isEmpty) return null;
    final product = Map<String, dynamic>.from(
      jsonDecode(rows.first['json']! as String) as Map,
    );
    if (rows.first['image_blob'] != null) {
      product['image_blob'] = rows.first['image_blob'];
    }
    return product;
  }

  Future<bool> isStandaloneMode() async => await localStoreProfile() != null;

  Future<CloudEntitlements> cloudEntitlements() async =>
      CloudEntitlements.fromMap(await appData('entitlements'));

  Future<bool> isFreshInstall() async {
    const tablesWithStoreData = [
      'app_data',
      'business_day',
      'cart_void_logs',
      'categories',
      'current_shift',
      'entitlements',
      'local_profile',
      'loyalty_customers',
      'loyalty_program',
      'offline_sales_queue',
      'pos_sequences',
      'product_batches',
      'products',
      'receipt_settings',
      'receipts',
      'staff',
      'stock_movements',
      'store_settings',
      'tenant',
      'drawer_movements',
      'sale_refunds',
      'sale_refund_items',
      'refund_settlements',
      'sale_payments',
      'sale_items',
    ];
    for (final table in tablesWithStoreData) {
      final count = Sqflite.firstIntValue(
        await db.rawQuery('SELECT COUNT(*) FROM $table'),
      );
      if (count != 0) return false;
    }
    return true;
  }

  Future<void> saveLocalStoreProfile(Map<String, dynamic> profile) => db.insert(
    'local_profile',
    {'id': 1, 'json': jsonEncode(profile)},
    conflictAlgorithm: ConflictAlgorithm.replace,
  );

  Future<Duration?> localPinLockRemaining() async {
    final profile = await localStoreProfile();
    final blockedUntil = DateTime.tryParse('${profile?['pin_blocked_until']}');
    if (blockedUntil == null) return null;
    final remaining = blockedUntil.difference(DateTime.now());
    return remaining.isNegative || remaining == Duration.zero
        ? null
        : remaining;
  }

  Future<void> recordLocalPinFailure() async {
    final profile = await localStoreProfile();
    if (profile == null) return;
    final failures = (profile['pin_failures'] as int? ?? 0) + 1;
    if (failures >= 5) {
      profile['pin_failures'] = 0;
      profile['pin_blocked_until'] = DateTime.now()
          .add(const Duration(seconds: 30))
          .toIso8601String();
    } else {
      profile['pin_failures'] = failures;
    }
    await saveLocalStoreProfile(profile);
  }

  Future<void> clearLocalPinFailures() async {
    final profile = await localStoreProfile();
    if (profile == null) return;
    profile
      ..remove('pin_failures')
      ..remove('pin_blocked_until');
    await saveLocalStoreProfile(profile);
  }

  Future<void> _guardFreeSkuLimit(DatabaseExecutor transaction) async {
    final profile = await transaction.query(
      'local_profile',
      columns: ['id'],
      where: 'id = 1',
      limit: 1,
    );
    if (profile.isEmpty) return;
    if (await _verifiedProInTransaction(transaction)) return;
    final products = await transaction.query('products', columns: ['json']);
    final count = products.where((row) {
      final decoded = jsonDecode('${row['json']}');
      return decoded is! Map || decoded['is_active'] != false;
    }).length;
    if (count >= StoreEntitlements.freeActiveSkuLimit) {
      throw ProTierRequiredException();
    }
  }

  Future<bool> _verifiedProInTransaction(DatabaseExecutor transaction) async {
    final profile = await transaction.query(
      'local_profile',
      columns: ['id'],
      where: 'id = 1',
      limit: 1,
    );
    if (profile.isEmpty) return false;
    final identityRows = await transaction.query(
      'app_store_identity',
      columns: ['store_uuid', 'license_token', 'last_seen_utc'],
      where: 'id = 1',
      limit: 1,
    );
    if (identityRows.isEmpty) return false;
    final identity = identityRows.single;
    final token = identity['license_token']?.toString();
    if (token == null || token.isEmpty) return false;
    final lastSeenRaw = identity['last_seen_utc']?.toString();
    final result =
        await OfflineLicenseVerifier(
          publicKeyBytes: _licensePublicKeyBytes ?? caPosEd25519PublicKeyBytes,
        ).verify(
          token: token,
          localStoreUuid: '${identity['store_uuid']}',
          nowUtc: DateTime.now().toUtc(),
          lastSeenUtc: lastSeenRaw == null
              ? null
              : DateTime.tryParse(lastSeenRaw)?.toUtc(),
        );
    return result.isPro;
  }

  Future<int> addLocalProduct({
    required String name,
    required double sellingPrice,
    required double openingStock,
    Map<String, dynamic>? performedBy,
  }) async {
    return db.transaction((transaction) async {
      await _guardFreeSkuLimit(transaction);
      final result = await transaction.rawQuery(
        'SELECT COALESCE(MAX(id), 0) + 1 AS next_id FROM products',
      );
      final id = result.first['next_id']! as int;
      final product = <String, dynamic>{
        'id': id,
        'client_uuid': const Uuid().v4(),
        'category_id': 1,
        'name': name,
        'sku': null,
        'barcode': null,
        'stock_qty': openingStock,
        'selling_price': sellingPrice,
        'track_inventory': true,
        'tax_category': 'standard',
        'cost_price': 0,
        'low_stock_threshold': 0,
        'allows_decimal_quantity': false,
        'unit_name': 'unit',
        'active_batches': <Map<String, dynamic>>[],
      };
      await transaction.insert('products', {
        'id': id,
        'category_id': 1,
        'name': name,
        'sku': null,
        'barcode': null,
        'stock_qty': openingStock,
        'selling_price': sellingPrice,
        'json': jsonEncode(product),
      });
      if (openingStock > 0) {
        await _insertStockMovement(
          transaction,
          product: product,
          movementType: 'stock_in',
          qtyChange: openingStock,
          qtyBefore: 0,
          qtyAfter: openingStock,
          unitCost: 0,
          reason: 'Opening stock',
          performedBy: performedBy,
        );
      }
      return id;
    });
  }

  Future<void> hydrate(
    Map<String, dynamic> data, {
    Map<String, dynamic>? localProfile,
    String? storeUuid,
  }) async {
    await db.transaction((transaction) async {
      final priorSettingsRows = await transaction.query(
        'store_settings',
        where: 'id = 1',
        limit: 1,
      );
      final priorSettingsRow = priorSettingsRows.isEmpty
          ? <String, Object?>{}
          : priorSettingsRows.first;
      final priorProductImages = <int, Object?>{
        for (final row in await transaction.query(
          'products',
          columns: ['id', 'image_blob'],
        ))
          if (row['id'] is int) row['id']! as int: row['image_blob'],
      };
      await transaction.delete(
        'app_data',
        where: "key NOT LIKE 'business_day:%'",
      );
      for (final table in [
        'categories',
        'products',
        'staff',
        'loyalty_customers',
        'product_batches',
      ]) {
        await transaction.delete(table);
      }
      for (final table in [
        'loyalty_program',
        'business_day',
        'current_shift',
        'tenant',
        'entitlements',
        'receipt_settings',
        'store_settings',
      ]) {
        await transaction.delete(table);
      }
      for (final key in ['latest_z_reading', 'subscription', 'permissions']) {
        if (!data.containsKey(key)) continue;
        await transaction.insert('app_data', {
          'key': key,
          'json': jsonEncode(data[key]),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      for (final key in ['tenant', 'entitlements', 'receipt_settings']) {
        await transaction.insert(key, {
          'id': 1,
          'json': jsonEncode(data[key]),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      final storeSettings = data['store_settings'] is Map
          ? Map<String, dynamic>.from(data['store_settings'] as Map)
          : <String, dynamic>{
              for (final key in [
                'allow_negative_stock',
                'require_pin_for_line_void',
                'vat_registered',
                'vat_rate',
              ])
                if (data.containsKey(key)) key: data[key],
            };
      final priorSettingsJson = priorSettingsRows.isEmpty
          ? <String, dynamic>{}
          : Map<String, dynamic>.from(
              jsonDecode(priorSettingsRow['json']! as String) as Map,
            );
      for (final key in [
        'pos_view_mode',
        'theme_seed_key',
        'show_product_images',
        'printer_enabled',
        'printer_transport',
        'printer_target',
        'printer_paper_mm',
        'open_drawer_on_cash',
        'drawer_kick_pin',
        'receipt_footer_text',
      ]) {
        storeSettings[key] =
            priorSettingsRow[key] ??
            priorSettingsJson[key] ??
            storeSettings[key];
      }
      await transaction.insert('store_settings', {
        'id': 1,
        'allow_negative_stock': _nullableBool(
          storeSettings['allow_negative_stock'],
        ),
        'require_pin_for_line_void': _nullableBool(
          storeSettings['require_pin_for_line_void'],
        ),
        'vat_registered': _nullableBool(storeSettings['vat_registered']),
        'vat_rate': storeSettings['vat_rate'] == null
            ? null
            : _number(storeSettings['vat_rate']),
        'store_logo_blob': priorSettingsRow['store_logo_blob'],
        'gcash_qr_blob': priorSettingsRow['gcash_qr_blob'],
        'maya_qr_blob': priorSettingsRow['maya_qr_blob'],
        'pos_view_mode': storeSettings['pos_view_mode'] ?? 'TOUCH_TILE',
        'theme_seed_key': storeSettings['theme_seed_key'] ?? 'EMERALD',
        'show_product_images': _nullableBool(
          storeSettings['show_product_images'] ?? true,
        ),
        'printer_enabled': _nullableBool(
          storeSettings['printer_enabled'] ?? false,
        ),
        'printer_transport': storeSettings['printer_transport'] ?? 'NONE',
        'printer_target': storeSettings['printer_target'],
        'printer_paper_mm': storeSettings['printer_paper_mm'] ?? 58,
        'open_drawer_on_cash': _nullableBool(
          storeSettings['open_drawer_on_cash'] ?? false,
        ),
        'drawer_kick_pin': storeSettings['drawer_kick_pin'] ?? 2,
        'receipt_footer_text':
            storeSettings['receipt_footer_text'] ??
            'Thank you for your purchase!',
        'json': jsonEncode(storeSettings),
      });
      for (final value in _maps(data['categories'])) {
        final rawColor = value['color'];
        final color = rawColor is String && rawColor.trim().isNotEmpty
            ? rawColor.trim()
            : null;
        final category = <String, dynamic>{...value, 'color': color};
        await transaction.insert('categories', {
          'id': category['id'],
          'name': category['name'] ?? '',
          'slug': category['slug'] ?? '',
          'sort_order': category['sort_order'] ?? 0,
          'color': color,
          'json': jsonEncode(category),
        });
      }
      for (final value in _maps(data['products'])) {
        final product = Map<String, dynamic>.from(value)..remove('image_blob');
        product['reorder_level'] =
            _nullableNumber(product['reorder_level']) ??
            _nullableNumber(product['low_stock_threshold']);
        await transaction.insert('products', {
          'id': product['id'],
          'category_id': product['category_id'],
          'name': product['name'] ?? '',
          'sku': product['sku'],
          'barcode': product['barcode'],
          'stock_qty': _number(product['stock_qty']),
          'selling_price': _number(product['selling_price']),
          'reorder_level': product['reorder_level'],
          'image_blob': product['id'] is int
              ? priorProductImages[product['id'] as int]
              : null,
          'json': jsonEncode(product),
        });
        final openingStock = _number(value['stock_qty']);
        if (localProfile != null &&
            value['track_inventory'] == true &&
            openingStock > 0) {
          await _insertStockMovement(
            transaction,
            product: value,
            movementType: 'stock_in',
            qtyChange: openingStock,
            qtyBefore: 0,
            qtyAfter: openingStock,
            unitCost: _number(value['cost_price']),
            reason: 'Opening stock',
            performedBy: _maps(data['staff'])
                .where(
                  (member) =>
                      member['role'] == 'owner' ||
                      member['role'] == 'tenant_admin',
                )
                .firstOrNull,
          );
        }
        for (final batch in _maps(value['active_batches'])) {
          await transaction.insert('product_batches', {
            'product_id': value['id'],
            'batch_number': batch['batch_number'],
            'expiry_date': batch['expiry_date'],
            'qty_change': batch['qty_change'] == null
                ? null
                : _number(batch['qty_change']),
            'qty_after': batch['qty_after'] == null
                ? null
                : _number(batch['qty_after']),
            'json': jsonEncode(batch),
          });
        }
      }
      for (final value in _maps(data['staff'])) {
        await transaction.insert('staff', {
          'id': value['id'],
          'name': value['name'] ?? '',
          'role': value['role'] ?? '',
          'offline_verifier': value['offline_verifier'] == null
              ? null
              : jsonEncode(value['offline_verifier']),
          'json': jsonEncode(value),
        });
      }
      for (final value in _maps(data['loyalty_customers'])) {
        await transaction.insert('loyalty_customers', {
          'id': value['id'],
          'name': value['name'] ?? '',
          'phone': value['phone'] ?? '',
          'stamps_balance': value['stamps_balance'] ?? 0,
          'json': jsonEncode(value),
        });
      }
      await transaction.insert('loyalty_program', {
        'id': 1,
        'json': data['loyalty_program'] == null
            ? null
            : jsonEncode(data['loyalty_program']),
      });
      await transaction.insert('business_day', {
        'id': 1,
        'json': data['business_day'] == null
            ? null
            : jsonEncode(data['business_day']),
      });
      if (storeUuid != null && storeUuid.isNotEmpty) {
        await transaction.insert('app_data', {
          'key': _businessDayStoreKey(storeUuid),
          'json': jsonEncode(data['business_day']),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await transaction.insert('current_shift', {
        'id': 1,
        'uuid': data['current_shift']?['uuid'],
        'json': data['current_shift'] == null
            ? null
            : jsonEncode(data['current_shift']),
      });
      final currentShift = data['current_shift'];
      if (currentShift is Map) {
        await _registerShift(
          transaction,
          Map<String, dynamic>.from(currentShift),
        );
      }
      if (localProfile != null) {
        await transaction.insert('local_profile', {
          'id': 1,
          'json': jsonEncode(localProfile),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      } else {
        await transaction.insert('app_data', {
          'key': 'last_bootstrap_at',
          'json': jsonEncode({
            'value': DateTime.now().toUtc().toIso8601String(),
          }),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    });
  }

  static List<Map<String, dynamic>> _maps(dynamic value) {
    if (value is! List) return [];
    return value
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
  }

  static double _number(dynamic value) =>
      value is num ? value.toDouble() : double.tryParse('$value') ?? 0;

  static double? _nullableNumber(dynamic value) {
    if (value == null || '$value'.trim().isEmpty) return null;
    final number = value is num ? value.toDouble() : double.tryParse('$value');
    return number != null && number.isFinite ? number : null;
  }

  static int _moneyToCents(dynamic value) => (_number(value) * 100).round();

  static int? _nullableBool(dynamic value) {
    if (value is bool) return value ? 1 : 0;
    if (value is num) return value == 0 ? 0 : 1;
    if (value is String) {
      if (value.toLowerCase() == 'true' || value == '1') return 1;
      if (value.toLowerCase() == 'false' || value == '0') return 0;
    }
    return null;
  }

  Future<Map<String, dynamic>?> storeSettings() async {
    final rows = await db.query('store_settings', where: 'id = 1', limit: 1);
    final row = rows.isEmpty ? <String, Object?>{} : rows.first;
    final stored = rows.isEmpty
        ? <String, dynamic>{}
        : Map<String, dynamic>.from(jsonDecode(row['json']! as String) as Map);
    final legacyRegime = stored['vat_registered'] == true
        ? 'VAT_REGISTERED'
        : 'NON_VAT';
    final taxRegime = '${stored['tax_regime'] ?? legacyRegime}';
    return {
      'allow_negative_stock': true,
      'require_pin_for_line_void': false,
      'vat_rate': 12.0,
      'manual_discount_pin_threshold': 0.0,
      ...stored,
      'pos_view_mode':
          row['pos_view_mode'] ?? stored['pos_view_mode'] ?? 'TOUCH_TILE',
      'theme_seed_key':
          row['theme_seed_key'] ?? stored['theme_seed_key'] ?? 'EMERALD',
      'show_product_images':
          _nullableBool(
            row['show_product_images'] ?? stored['show_product_images'],
          ) !=
          0,
      'store_logo_blob': row['store_logo_blob'] ?? stored['store_logo_blob'],
      'gcash_qr_blob': row['gcash_qr_blob'] ?? stored['gcash_qr_blob'],
      'maya_qr_blob': row['maya_qr_blob'] ?? stored['maya_qr_blob'],
      'printer_enabled':
          _nullableBool(
            row['printer_enabled'] ?? stored['printer_enabled'] ?? false,
          ) !=
          0,
      'printer_transport':
          row['printer_transport'] ?? stored['printer_transport'] ?? 'NONE',
      'printer_target': row['printer_target'] ?? stored['printer_target'],
      'printer_paper_mm':
          row['printer_paper_mm'] ?? stored['printer_paper_mm'] ?? 58,
      'open_drawer_on_cash':
          _nullableBool(
            row['open_drawer_on_cash'] ??
                stored['open_drawer_on_cash'] ??
                false,
          ) !=
          0,
      'drawer_kick_pin':
          row['drawer_kick_pin'] ?? stored['drawer_kick_pin'] ?? 2,
      'receipt_footer_text':
          row['receipt_footer_text'] ??
          stored['receipt_footer_text'] ??
          'Thank you for your purchase!',
      'tax_regime': taxRegime,
      'vat_registered': taxRegime == 'VAT_REGISTERED',
    };
  }

  Future<void> saveDeviceSettings({
    required Map<String, dynamic> settings,
  }) async {
    const deviceKeys = {
      'pos_view_mode',
      'theme_seed_key',
      'show_product_images',
      'printer_enabled',
      'printer_transport',
      'printer_target',
      'printer_paper_mm',
      'open_drawer_on_cash',
      'drawer_kick_pin',
      'receipt_footer_text',
    };
    final unexpectedKeys = settings.keys
        .where((key) => !deviceKeys.contains(key))
        .toList();
    if (unexpectedKeys.isNotEmpty) {
      throw ArgumentError.value(unexpectedKeys, 'settings');
    }

    final updates = Map<String, dynamic>.from(settings);
    final existingSettings = await storeSettings() ?? const <String, dynamic>{};
    if (await isStandaloneMode()) {
      final entitlements = await currentEntitlements();
      if (entitlements.isFree &&
          ((updates['printer_paper_mm'] == 80 &&
                  existingSettings['printer_paper_mm'] != 80) ||
              (updates['open_drawer_on_cash'] == true &&
                  existingSettings['open_drawer_on_cash'] != true))) {
        throw ProTierRequiredException('This setting requires CA-POS Pro.');
      }
    }

    final printerTransport =
        '${updates['printer_transport'] ?? existingSettings['printer_transport'] ?? 'NONE'}';
    if (!{
      'NONE',
      'WINDOWS_SPOOLER',
      'ANDROID_BLUETOOTH',
    }.contains(printerTransport)) {
      throw ArgumentError.value(printerTransport, 'printer_transport');
    }
    final printerPaper = _intOrNull(
      updates['printer_paper_mm'] ?? existingSettings['printer_paper_mm'] ?? 58,
    );
    if (printerPaper != 58 && printerPaper != 80) {
      throw ArgumentError.value(printerPaper, 'printer_paper_mm');
    }
    final drawerPin = _intOrNull(
      updates['drawer_kick_pin'] ?? existingSettings['drawer_kick_pin'] ?? 2,
    );
    if (drawerPin != 2 && drawerPin != 5) {
      throw ArgumentError.value(drawerPin, 'drawer_kick_pin');
    }

    await db.transaction((transaction) async {
      final rows = await transaction.query(
        'store_settings',
        where: 'id = 1',
        limit: 1,
      );
      final row = rows.isEmpty ? <String, Object?>{} : rows.first;
      final stored = rows.isEmpty
          ? <String, dynamic>{}
          : Map<String, dynamic>.from(
              jsonDecode(row['json']! as String) as Map,
            );
      final persistedSettings = <String, dynamic>{...stored, ...updates}
        ..remove('store_logo_blob')
        ..remove('gcash_qr_blob')
        ..remove('maya_qr_blob');
      final values = <String, Object?>{
        'pos_view_mode':
            updates['pos_view_mode'] ?? row['pos_view_mode'] ?? 'TOUCH_TILE',
        'theme_seed_key':
            updates['theme_seed_key'] ?? row['theme_seed_key'] ?? 'EMERALD',
        'show_product_images': _nullableBool(
          updates['show_product_images'] ?? row['show_product_images'] ?? true,
        ),
        'printer_enabled': _nullableBool(
          updates['printer_enabled'] ?? row['printer_enabled'] ?? false,
        ),
        'printer_transport':
            updates['printer_transport'] ?? row['printer_transport'] ?? 'NONE',
        'printer_target': updates.containsKey('printer_target')
            ? updates['printer_target']
            : row['printer_target'],
        'printer_paper_mm': printerPaper,
        'open_drawer_on_cash': _nullableBool(
          updates['open_drawer_on_cash'] ?? row['open_drawer_on_cash'] ?? false,
        ),
        'drawer_kick_pin': drawerPin,
        'receipt_footer_text':
            updates['receipt_footer_text'] ??
            row['receipt_footer_text'] ??
            'Thank you for your purchase!',
        'json': jsonEncode(persistedSettings),
      };

      if (rows.isEmpty) {
        await transaction.insert('store_settings', {'id': 1, ...values});
      } else {
        await transaction.update('store_settings', values, where: 'id = 1');
      }
    });
  }

  Future<String> storeUuid() async {
    final rows = await db.query(
      'app_store_identity',
      columns: ['store_uuid'],
      where: 'id = 1',
      limit: 1,
    );
    if (rows.isEmpty) throw StateError('Store identity is unavailable.');
    return '${rows.single['store_uuid']}';
  }

  Future<Map<String, dynamic>> licenseIdentity() async {
    final rows = await db.query(
      'app_store_identity',
      where: 'id = 1',
      limit: 1,
    );
    if (rows.isEmpty) throw StateError('Store identity is unavailable.');
    return Map<String, dynamic>.from(rows.single);
  }

  Future<LicenseVerificationResult> verifyLicense({
    List<int>? publicKeyBytes,
    DateTime? nowUtc,
  }) async {
    if (!await isStandaloneMode()) return LicenseVerificationResult.free();
    final identity = await licenseIdentity();
    final storeUuid = '${identity['store_uuid']}';
    final token = identity['license_token']?.toString();
    if (token == null || token.trim().isEmpty) {
      return LicenseVerificationResult.free();
    }
    final lastSeenRaw = identity['last_seen_utc']?.toString();
    final lastSeen = lastSeenRaw == null
        ? null
        : DateTime.tryParse(lastSeenRaw)?.toUtc();
    final result =
        await OfflineLicenseVerifier(
          publicKeyBytes:
              publicKeyBytes ??
              _licensePublicKeyBytes ??
              caPosEd25519PublicKeyBytes,
        ).verify(
          token: token,
          localStoreUuid: storeUuid,
          nowUtc: (nowUtc ?? DateTime.now()).toUtc(),
          lastSeenUtc: lastSeen,
        );
    if (result.isPro) {
      final utcNow = (nowUtc ?? DateTime.now()).toUtc();
      final nextLastSeen = lastSeen == null || utcNow.isAfter(lastSeen)
          ? utcNow
          : lastSeen;
      await db.update('app_store_identity', {
        'last_seen_utc': nextLastSeen.toIso8601String(),
      }, where: 'id = 1');
    }
    return result;
  }

  Future<LicenseVerificationResult> activateLicense(
    String token, {
    List<int>? publicKeyBytes,
    DateTime? nowUtc,
  }) async {
    if (!await isStandaloneMode()) {
      throw StateError(
        'CAPOS1 licenses are only available in Standalone mode.',
      );
    }
    final identity = await licenseIdentity();
    final result =
        await OfflineLicenseVerifier(
          publicKeyBytes:
              publicKeyBytes ??
              _licensePublicKeyBytes ??
              caPosEd25519PublicKeyBytes,
        ).verify(
          token: token,
          localStoreUuid: '${identity['store_uuid']}',
          nowUtc: (nowUtc ?? DateTime.now()).toUtc(),
          lastSeenUtc: identity['last_seen_utc'] == null
              ? null
              : DateTime.tryParse('${identity['last_seen_utc']}')?.toUtc(),
        );
    if (!result.isPro) return result;
    await db.update('app_store_identity', {
      'license_token': token.trim(),
      'last_seen_utc': (nowUtc ?? DateTime.now()).toUtc().toIso8601String(),
    }, where: 'id = 1');
    return result;
  }

  Future<void> removeLicense() async {
    if (!await isStandaloneMode()) {
      throw StateError(
        'CAPOS1 licenses are only available in Standalone mode.',
      );
    }
    await db.update('app_store_identity', {
      'license_token': null,
    }, where: 'id = 1');
  }

  Future<StoreEntitlements> currentEntitlements({
    List<int>? publicKeyBytes,
  }) async {
    if (!await isStandaloneMode()) return const StoreEntitlements.free();
    final result = await verifyLicense(publicKeyBytes: publicKeyBytes);
    return result.isPro
        ? const StoreEntitlements.pro()
        : const StoreEntitlements.free();
  }

  Future<void> parkOrder({
    required String id,
    required String label,
    String? note,
    required Map<String, dynamic> cartPayload,
    required int itemCount,
    required int subtotalCentavos,
    String? createdByUserId,
    String? createdByRole,
    DateTime? createdAt,
  }) async {
    final trimmedLabel = label.trim();
    if (id.trim().isEmpty ||
        trimmedLabel.isEmpty ||
        itemCount <= 0 ||
        subtotalCentavos < 0) {
      throw ArgumentError('Parked order ID, label, and totals must be valid.');
    }
    await db.transaction((transaction) async {
      await transaction.insert('parked_orders', {
        'id': id,
        'label': trimmedLabel,
        'note': note?.trim().isEmpty == true ? null : note?.trim(),
        'cart_payload_json': jsonEncode(cartPayload),
        'item_count': itemCount,
        'subtotal_centavos': subtotalCentavos,
        'created_by_user_id': createdByUserId,
        'created_by_role': createdByRole,
        'created_at': (createdAt ?? DateTime.now()).toUtc().toIso8601String(),
      });
    });
  }

  Future<List<Map<String, dynamic>>> parkedOrders() async => (await db.query(
    'parked_orders',
    orderBy: 'created_at DESC',
  )).map(Map<String, dynamic>.from).toList();

  Future<Map<String, dynamic>?> parkedOrderById(String id) async {
    final rows = await db.query(
      'parked_orders',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : Map<String, dynamic>.from(rows.single);
  }

  Future<Map<String, dynamic>?> resumeParkedOrder(
    String id,
  ) async => db.transaction((transaction) async {
    final rows = await transaction.query(
      'parked_orders',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    await transaction.delete('parked_orders', where: 'id = ?', whereArgs: [id]);
    final order = Map<String, dynamic>.from(rows.single);
    order['cart_payload'] = jsonDecode(order['cart_payload_json']! as String);
    return order;
  });

  Future<bool> discardParkedOrder(String id) async =>
      await db.delete('parked_orders', where: 'id = ?', whereArgs: [id]) == 1;

  Future<void> saveBackofficeSettings({
    required Map<String, dynamic> storeSettings,
    required Map<String, dynamic> receiptSettings,
    Map<String, dynamic>? localProfile,
  }) async {
    final settings = Map<String, dynamic>.from(storeSettings);
    final existingSettings =
        await this.storeSettings() ?? const <String, dynamic>{};
    if (await isStandaloneMode() && (await currentEntitlements()).isFree) {
      final proSettingsChanged =
          (settings['loyalty_enabled'] == true &&
              existingSettings['loyalty_enabled'] != true) ||
          (settings['printer_paper_mm'] == 80 &&
              existingSettings['printer_paper_mm'] != 80) ||
          (settings['open_drawer_on_cash'] == true &&
              existingSettings['open_drawer_on_cash'] != true);
      if (proSettingsChanged) {
        throw ProTierRequiredException('This setting requires CA-POS Pro.');
      }
    }
    final taxRegime =
        '${settings['tax_regime'] ?? (settings['vat_registered'] == true ? 'VAT_REGISTERED' : 'NON_VAT')}';
    if (!{'VAT_REGISTERED', 'NON_VAT', 'PERCENTAGE_TAX'}.contains(taxRegime)) {
      throw ArgumentError.value(taxRegime, 'tax_regime');
    }
    settings['tax_regime'] = taxRegime;
    settings['vat_registered'] = taxRegime == 'VAT_REGISTERED';
    final discountThreshold = _number(
      settings['manual_discount_pin_threshold'] ?? 0,
    );
    if (!discountThreshold.isFinite ||
        discountThreshold < 0 ||
        discountThreshold > 1000000) {
      throw ArgumentError.value(
        discountThreshold,
        'manual_discount_pin_threshold',
        'Must be between 0 and 1,000,000 pesos.',
      );
    }
    settings['manual_discount_pin_threshold'] = discountThreshold;
    final printerTransport = '${settings['printer_transport'] ?? 'NONE'}';
    if (!{
      'NONE',
      'WINDOWS_SPOOLER',
      'ANDROID_BLUETOOTH',
    }.contains(printerTransport)) {
      throw ArgumentError.value(printerTransport, 'printer_transport');
    }
    final printerPaper = _intOrNull(settings['printer_paper_mm'] ?? 58);
    if (printerPaper != 58 && printerPaper != 80) {
      throw ArgumentError.value(printerPaper, 'printer_paper_mm');
    }
    final drawerPin = _intOrNull(settings['drawer_kick_pin'] ?? 2);
    if (drawerPin != 2 && drawerPin != 5) {
      throw ArgumentError.value(drawerPin, 'drawer_kick_pin');
    }
    final hasLoyaltyConfig =
        settings.containsKey('loyalty_enabled') ||
        settings.containsKey('loyalty_spend_centavos_per_point') ||
        settings.containsKey('loyalty_redeem_centavos_per_point');
    if (hasLoyaltyConfig) {
      settings.putIfAbsent('loyalty_enabled', () => false);
      settings.putIfAbsent('loyalty_spend_centavos_per_point', () => 10000);
      settings.putIfAbsent('loyalty_redeem_centavos_per_point', () => 100);
      for (final key in [
        'loyalty_spend_centavos_per_point',
        'loyalty_redeem_centavos_per_point',
      ]) {
        final value = _intOrNull(settings[key]);
        if (value == null || value <= 0) {
          throw ArgumentError.value(value, key, 'Must be a positive integer.');
        }
        settings[key] = value;
      }
      settings['loyalty_enabled'] = settings['loyalty_enabled'] == true;
    }
    final vatRate = _number(settings['vat_rate']);
    if (!vatRate.isFinite || vatRate < 0 || vatRate > 100) {
      throw ArgumentError.value(
        vatRate,
        'vat_rate',
        'Must be between 0 and 100',
      );
    }
    final receipt = Map<String, dynamic>.from(receiptSettings);
    final paperWidth = receipt['receipt_paper_width'];
    if (paperWidth != null && paperWidth != '58mm' && paperWidth != '80mm') {
      throw ArgumentError.value(
        paperWidth,
        'receipt_paper_width',
        'Must be 58mm or 80mm',
      );
    }
    final storeName = '${receipt['store_name'] ?? ''}'.trim();
    if (storeName.isEmpty) throw ArgumentError.value(storeName, 'store_name');
    final receiptPrefix = '${receipt['receipt_prefix'] ?? 'SI'}'.trim();
    if (!RegExp(r'^[A-Za-z0-9]{1,10}$').hasMatch(receiptPrefix)) {
      throw ArgumentError('Receipt prefix must be 1 to 10 letters or digits.');
    }
    receipt['store_name'] = storeName;
    receipt['receipt_prefix'] = receiptPrefix.toUpperCase();
    await db.transaction((transaction) async {
      final priorRows = await transaction.query(
        'store_settings',
        where: 'id = 1',
        limit: 1,
      );
      final prior = priorRows.isEmpty ? <String, Object?>{} : priorRows.first;
      final persistedSettings = Map<String, dynamic>.from(settings)
        ..remove('store_logo_blob')
        ..remove('gcash_qr_blob')
        ..remove('maya_qr_blob');
      await transaction.insert('store_settings', {
        'id': 1,
        'allow_negative_stock': _nullableBool(settings['allow_negative_stock']),
        'require_pin_for_line_void': _nullableBool(
          settings['require_pin_for_line_void'],
        ),
        'vat_registered': _nullableBool(settings['vat_registered']),
        'vat_rate': vatRate,
        'tax_regime': taxRegime,
        'store_logo_blob':
            settings['store_logo_blob'] ?? prior['store_logo_blob'],
        'gcash_qr_blob': settings['gcash_qr_blob'] ?? prior['gcash_qr_blob'],
        'maya_qr_blob': settings['maya_qr_blob'] ?? prior['maya_qr_blob'],
        'pos_view_mode':
            settings['pos_view_mode'] ?? prior['pos_view_mode'] ?? 'TOUCH_TILE',
        'theme_seed_key':
            settings['theme_seed_key'] ?? prior['theme_seed_key'] ?? 'EMERALD',
        'show_product_images': _nullableBool(
          settings['show_product_images'] ??
              prior['show_product_images'] ??
              true,
        ),
        'printer_enabled': _nullableBool(
          settings['printer_enabled'] ?? prior['printer_enabled'] ?? false,
        ),
        'printer_transport':
            settings['printer_transport'] ??
            prior['printer_transport'] ??
            'NONE',
        'printer_target': settings['printer_target'] ?? prior['printer_target'],
        'printer_paper_mm':
            settings['printer_paper_mm'] ?? prior['printer_paper_mm'] ?? 58,
        'open_drawer_on_cash': _nullableBool(
          settings['open_drawer_on_cash'] ??
              prior['open_drawer_on_cash'] ??
              false,
        ),
        'drawer_kick_pin':
            settings['drawer_kick_pin'] ?? prior['drawer_kick_pin'] ?? 2,
        'receipt_footer_text':
            settings['receipt_footer_text'] ??
            prior['receipt_footer_text'] ??
            'Thank you for your purchase!',
        'json': jsonEncode(persistedSettings),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await transaction.insert('receipt_settings', {
        'id': 1,
        'json': jsonEncode(receipt),
      }, conflictAlgorithm: ConflictAlgorithm.replace);

      final localRows = await transaction.query(
        'local_profile',
        where: 'id = 1',
        limit: 1,
      );
      if (localProfile != null && localRows.isNotEmpty) {
        final profile = Map<String, dynamic>.from(localProfile)
          ..['store_name'] = storeName
          ..['address'] = receipt['receipt_address']
          ..['contact_number'] = receipt['receipt_contact']
          ..['tin'] = receipt['tin'];
        await transaction.update('local_profile', {
          'json': jsonEncode(profile),
        }, where: 'id = 1');
      }

      final tenantRows = await transaction.query(
        'tenant',
        columns: ['json'],
        where: 'id = 1',
        limit: 1,
      );
      if (tenantRows.isNotEmpty && tenantRows.first['json'] != null) {
        final tenant = Map<String, dynamic>.from(
          jsonDecode(tenantRows.first['json']! as String) as Map,
        )..['name'] = storeName;
        await transaction.update('tenant', {
          'json': jsonEncode(tenant),
        }, where: 'id = 1');
      }
    });
  }

  Future<void> savePosPreferences({
    String? viewMode,
    String? themeSeedKey,
    bool? showProductImages,
  }) async {
    if (viewMode != null &&
        viewMode != 'TOUCH_TILE' &&
        viewMode != 'SCAN_FIRST') {
      throw ArgumentError.value(viewMode, 'viewMode');
    }
    const themeKeys = {'EMERALD', 'OCEAN', 'AMBER', 'SLATE'};
    if (themeSeedKey != null && !themeKeys.contains(themeSeedKey)) {
      throw ArgumentError.value(themeSeedKey, 'themeSeedKey');
    }
    await db.insert('store_settings', {
      'id': 1,
      'json': '{}',
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    final values = <String, Object?>{};
    if (viewMode != null) values['pos_view_mode'] = viewMode;
    if (themeSeedKey != null) values['theme_seed_key'] = themeSeedKey;
    if (showProductImages != null) {
      values['show_product_images'] = showProductImages ? 1 : 0;
    }
    if (values.isNotEmpty) {
      await db.update('store_settings', values, where: 'id = 1');
    }
  }

  Future<void> savePrinterSettings({
    required bool enabled,
    required String transport,
    String? target,
    required int paperWidthMm,
    required bool openDrawerOnCash,
    required int drawerKickPin,
    required String footerText,
  }) async {
    if (!{'NONE', 'WINDOWS_SPOOLER', 'ANDROID_BLUETOOTH'}.contains(transport)) {
      throw ArgumentError.value(transport, 'transport');
    }
    if (paperWidthMm != 58 && paperWidthMm != 80) {
      throw ArgumentError.value(paperWidthMm, 'paperWidthMm');
    }
    if (drawerKickPin != 2 && drawerKickPin != 5) {
      throw ArgumentError.value(drawerKickPin, 'drawerKickPin');
    }
    final existingSettings = await storeSettings() ?? const <String, dynamic>{};
    if ((paperWidthMm == 80 && existingSettings['printer_paper_mm'] != 80 ||
            openDrawerOnCash &&
                existingSettings['open_drawer_on_cash'] != true) &&
        (await currentEntitlements()).isFree) {
      throw ProTierRequiredException(
        '80mm paper and automatic cash drawer kick require CA-POS Pro.',
      );
    }
    await db.insert('store_settings', {
      'id': 1,
      'json': '{}',
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    await db.update('store_settings', {
      'printer_enabled': enabled ? 1 : 0,
      'printer_transport': transport,
      'printer_target': target?.trim().isEmpty == true ? null : target?.trim(),
      'printer_paper_mm': paperWidthMm,
      'open_drawer_on_cash': openDrawerOnCash ? 1 : 0,
      'drawer_kick_pin': drawerKickPin,
      'receipt_footer_text': footerText,
    }, where: 'id = 1');
  }

  Future<void> saveBrandingImage({
    required String imageKey,
    Uint8List? bytes,
  }) async {
    const columns = {
      'store_logo': 'store_logo_blob',
      'gcash_qr': 'gcash_qr_blob',
      'maya_qr': 'maya_qr_blob',
    };
    final column = columns[imageKey];
    if (column == null) throw ArgumentError.value(imageKey, 'imageKey');
    if ((await currentEntitlements()).isFree) {
      throw ProTierRequiredException(
        'Custom store branding requires CA-POS Pro.',
      );
    }
    final normalized = bytes == null
        ? null
        : PosImageCodec.normalize(bytes, PosImageKind.branding);
    await db.insert('store_settings', {
      'id': 1,
      'json': '{}',
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    await db.update('store_settings', {column: normalized}, where: 'id = 1');
  }

  Future<void> saveProductImage({
    required int productId,
    Uint8List? bytes,
  }) async {
    final normalized = bytes == null
        ? null
        : PosImageCodec.normalize(bytes, PosImageKind.productThumbnail);
    final updated = await db.update(
      'products',
      {'image_blob': normalized},
      where: 'id = ?',
      whereArgs: [productId],
    );
    if (updated != 1) throw StateError('Product $productId was not found.');
  }

  Future<void> saveAppData(String key, Map<String, dynamic> value) => db.insert(
    'app_data',
    {'key': key, 'json': jsonEncode(value)},
    conflictAlgorithm: ConflictAlgorithm.replace,
  );

  Future<File> exportBackup({String? destinationPath}) async {
    if (databasePath == ':memory:' || !await File(databasePath).exists()) {
      throw StateError('A file-backed local database is required for backup.');
    }
    if (destinationPath != null) {
      final destination = path.normalize(path.absolute(destinationPath));
      final activeDatabase = path.normalize(path.absolute(databasePath));
      final sameFile = Platform.isWindows
          ? destination.toLowerCase() == activeDatabase.toLowerCase()
          : destination == activeDatabase;
      if (sameFile) {
        throw ArgumentError.value(
          destinationPath,
          'destinationPath',
          'Backup destination cannot replace the active database.',
        );
      }
    }
    final backedUpAt = DateTime.now().toUtc().toIso8601String();
    await saveAppData('last_backup_at', {'value': backedUpAt});
    await db.rawQuery('PRAGMA wal_checkpoint(FULL)');
    final backupFile = File(
      destinationPath ??
          path.join(
            Directory.systemTemp.path,
            'ca_pos_backup_${_timestamp(DateTime.now())}.db',
          ),
    );
    await backupFile.parent.create(recursive: true);
    await db.close();
    try {
      await File(databasePath).copy(backupFile.path);
    } finally {
      _db = await _openDatabase(databasePath);
    }
    return backupFile;
  }

  Future<void> restoreBackup(String sourcePath) async {
    await _restoreBackup(sourcePath);
  }

  Future<Map<String, dynamic>> restoreStandaloneBackup(
    String sourcePath,
  ) async {
    if (!await isFreshInstall()) {
      throw StateError(
        'Standalone restore is available only on a device with no existing store data.',
      );
    }
    await _restoreBackup(sourcePath, requireStandalone: true);
    final profile = await localStoreProfile();
    if (profile == null) {
      throw StateError('Restored backup is missing its local store profile.');
    }
    return profile;
  }

  Future<void> _restoreBackup(
    String sourcePath, {
    bool requireStandalone = false,
  }) async {
    final verificationFile = File(
      path.join(
        Directory.systemTemp.path,
        'ca_pos_restore_${const Uuid().v4()}.db',
      ),
    );
    try {
      await _validateBackup(
        sourcePath,
        verificationFile,
        requireStandalone: requireStandalone,
      );
      if (requireStandalone && !await isFreshInstall()) {
        throw StateError(
          'Standalone restore is available only on a device with no existing store data.',
        );
      }
      final liveFile = File(databasePath);
      final rollbackFile = File(
        '$databasePath.${_timestamp(DateTime.now())}.${const Uuid().v4().substring(0, 8)}.bak',
      );
      if (!await liveFile.exists()) {
        throw StateError('The active POS database file could not be found.');
      }
      await db.close();
      try {
        await liveFile.rename(rollbackFile.path);
        try {
          await verificationFile.copy(databasePath);
          _db = await _openDatabase(databasePath);
        } catch (error) {
          final replacement = File(databasePath);
          if (await replacement.exists()) await replacement.delete();
          await rollbackFile.rename(databasePath);
          _db = await _openDatabase(databasePath);
          throw StateError(
            'Restore failed; the original database was restored: $error',
          );
        }
      } catch (_) {
        if (!await File(databasePath).exists() && await rollbackFile.exists()) {
          await rollbackFile.rename(databasePath);
        }
        if (!await _isDatabaseOpen()) {
          _db = await _openDatabase(databasePath);
        }
        rethrow;
      }
    } finally {
      if (await verificationFile.exists()) {
        await verificationFile.delete();
      }
    }
  }

  Future<void> _validateBackup(
    String sourcePath,
    File verificationFile, {
    bool requireStandalone = false,
  }) async {
    final source = File(sourcePath);
    if (!await source.exists()) throw StateError('Backup file was not found.');
    final handle = await source.open();
    late final List<int> header;
    try {
      header = await handle.read(16);
    } finally {
      await handle.close();
    }
    const sqliteHeader = 'SQLite format 3\u0000';
    if (String.fromCharCodes(header) != sqliteHeader) {
      throw const FormatException(
        'The selected file is not a SQLite database.',
      );
    }
    await source.copy(verificationFile.path);
    final verificationDb = await openDatabase(
      verificationFile.path,
      readOnly: true,
    );
    try {
      final integrity = await verificationDb.rawQuery('PRAGMA integrity_check');
      if (integrity.isEmpty || integrity.first.values.first != 'ok') {
        throw const FormatException('Backup failed SQLite integrity_check.');
      }
      final rows = await verificationDb.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table'",
      );
      final tables = rows.map((row) => row['name']).whereType<String>().toSet();
      final version = Sqflite.firstIntValue(
        await verificationDb.rawQuery('PRAGMA user_version'),
      );
      if (version == null || version < 5 || version > 17) {
        throw FormatException(
          'Unsupported CA-POS database version: ${version ?? 'unknown'}.',
        );
      }
      final requiredTables = <String>{
        'app_data',
        'categories',
        'products',
        'staff',
        'loyalty_customers',
        'loyalty_program',
        'business_day',
        'current_shift',
        'offline_sales_queue',
        'tenant',
        'entitlements',
        'receipt_settings',
        'product_batches',
        'local_profile',
        'store_settings',
        if (version >= 15) 'app_store_identity',
        if (version >= 16) 'loyalty_transaction_sync',
        'receipts',
        'pos_sequences',
        'cart_void_logs',
        if (version >= 6) 'stock_movements',
        if (version >= 7) 'shifts',
        if (version >= 8) 'drawer_movements',
        if (version >= 8) 'sale_refunds',
        if (version >= 8) 'sale_refund_items',
        if (version >= 8) 'refund_settlements',
        if (version >= 10) 'sale_payments',
        if (version >= 10) 'sale_items',
        if (version >= 11) 'parked_orders',
        if (version >= 12) 'customers',
        if (version >= 12) 'loyalty_transactions',
      };
      if (!tables.containsAll(requiredTables)) {
        throw const FormatException(
          'Backup is missing required CA-POS tables for its schema version.',
        );
      }
      if (requireStandalone) {
        final profiles = await verificationDb.query(
          'local_profile',
          where: 'id = 1',
          limit: 1,
        );
        if (profiles.isEmpty) {
          throw const FormatException(
            'Backup does not contain a standalone store profile.',
          );
        }
        final profileJson = jsonDecode(profiles.first['json']! as String);
        if (profileJson is! Map ||
            profileJson['mode'] != 'standalone' ||
            profileJson['store_uuid'] is! String ||
            (profileJson['store_uuid'] as String).isEmpty ||
            profileJson['store_name'] is! String ||
            (profileJson['store_name'] as String).trim().isEmpty) {
          throw const FormatException(
            'Backup does not contain a valid standalone store profile.',
          );
        }

        final staffRows = await verificationDb.query('staff');
        final hasActiveOwnerWithPin = staffRows.any((row) {
          final memberJson = jsonDecode(row['json']! as String);
          if (memberJson is! Map) return false;
          final member = Map<String, dynamic>.from(memberJson);
          return _isOwnerRole(member['role']) &&
              member['is_active'] != false &&
              _hasOfflineVerifier(member['offline_verifier']);
        });
        if (!hasActiveOwnerWithPin) {
          throw const FormatException(
            'Backup must contain an active Owner account with a valid PIN.',
          );
        }
      }
    } finally {
      await verificationDb.close();
    }
  }

  Future<bool> _isDatabaseOpen() async {
    try {
      await _db.rawQuery('SELECT 1');
      return true;
    } on DatabaseException {
      return false;
    }
  }

  static String _timestamp(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}'
      '${value.month.toString().padLeft(2, '0')}'
      '${value.day.toString().padLeft(2, '0')}_'
      '${value.hour.toString().padLeft(2, '0')}'
      '${value.minute.toString().padLeft(2, '0')}'
      '${value.second.toString().padLeft(2, '0')}';

  Future<void> close() => db.close();

  Future<void> closeLocalBusinessDay({
    required Map<String, dynamic> reading,
    required double cumulativeGrandTotal,
  }) async {
    await db.transaction((transaction) async {
      await transaction.insert('app_data', {
        'key': 'latest_z_reading',
        'json': jsonEncode(reading),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await transaction.insert('app_data', {
        'key': 'cumulative_grand_total',
        'json': jsonEncode({'value': cumulativeGrandTotal}),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await transaction.insert('business_day', {
        'id': 1,
        'json': null,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await transaction.insert('current_shift', {
        'id': 1,
        'uuid': null,
        'json': null,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  Future<Map<String, dynamic>> reopenLocalBusinessDay({
    required String reason,
    required Map<String, dynamic> reopenedBy,
  }) async {
    if (reason.trim().length < 5) {
      throw ArgumentError.value(
        reason,
        'reason',
        'Reason must be at least 5 characters.',
      );
    }
    return db.transaction((transaction) async {
      final dayRows = await transaction.query(
        'business_day',
        columns: ['json'],
        where: 'id = 1',
        limit: 1,
      );
      Map<String, dynamic>? existing;
      if (dayRows.isNotEmpty && dayRows.first['json'] is String) {
        final decoded = jsonDecode(dayRows.first['json']! as String);
        if (decoded is Map) {
          existing = Map<String, dynamic>.from(decoded);
        }
      }
      if (existing != null &&
          '${existing['status'] ?? ''}'.toLowerCase() == 'open') {
        throw StateError('A business day is already open.');
      }

      final latestRows = await transaction.query(
        'app_data',
        columns: ['json'],
        where: 'key = ?',
        whereArgs: const ['latest_z_reading'],
        limit: 1,
      );
      Map<String, dynamic> reading = const {};
      if (latestRows.isNotEmpty && latestRows.first['json'] is String) {
        final decoded = jsonDecode(latestRows.first['json']! as String);
        if (decoded is Map) {
          reading = Map<String, dynamic>.from(decoded);
        }
      }
      final now = DateTime.now();
      final reopenedAt = now.toIso8601String();
      final businessDate =
          '${reading['business_date'] ?? now.toIso8601String().substring(0, 10)}';
      final reopenedDay = <String, dynamic>{
        'id': 1,
        'uuid': existing?['uuid'] ?? const Uuid().v4(),
        'business_date': businessDate,
        'status': 'open',
        'opened_at': reopenedAt,
        'opened_by': reopenedBy['id'],
        'reopen_reason': reason.trim(),
        'reopened_at': reopenedAt,
        'reopened_by': reopenedBy,
      };
      await transaction.insert('business_day', {
        'id': 1,
        'json': jsonEncode(reopenedDay),
      }, conflictAlgorithm: ConflictAlgorithm.replace);

      await transaction.insert('app_data', {
        'key': 'latest_z_reading',
        'json': jsonEncode({
          ...reading,
          'reopen_reason': reason.trim(),
          'reopened_at': reopenedAt,
          'reopened_by': reopenedBy,
        }),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      return reopenedDay;
    });
  }

  Future<ReceiptNumbers> allocateReceiptNumbers({
    required String businessDayId,
    required String businessDate,
    String prefix = 'SI',
  }) async {
    final safePrefix = RegExp(r'^[A-Za-z0-9]{1,10}$').hasMatch(prefix)
        ? prefix.toUpperCase()
        : 'SI';
    return db.transaction((transaction) async {
      final receipts = await transaction.query('receipts');
      var maxReceipt = 0;
      var maxDaily = 0;
      final receiptPattern = RegExp('^${RegExp.escape(safePrefix)}-([0-9]+)\$');
      for (final row in receipts) {
        final value = jsonDecode(row['receipt_json']! as String);
        if (value is! Map) continue;
        final receipt = Map<String, dynamic>.from(value);
        final sale = receipt['sale'] is Map
            ? Map<String, dynamic>.from(receipt['sale'] as Map)
            : receipt;
        final receiptNo =
            '${receipt['receipt_no'] ?? sale['order_number'] ?? ''}';
        final match = receiptPattern.firstMatch(receiptNo);
        if (match != null) {
          maxReceipt = max(maxReceipt, int.tryParse(match.group(1)!) ?? 0);
        }
        final storedDayId =
            '${receipt['business_day_id'] ?? sale['business_day_id'] ?? ''}';
        final soldAt = DateTime.tryParse('${sale['sold_at'] ?? ''}');
        final matchesDay =
            storedDayId == businessDayId ||
            (storedDayId.isEmpty &&
                soldAt?.toLocal().toIso8601String().substring(0, 10) ==
                    businessDate);
        if (matchesDay) {
          final daily = receipt['daily_order_no'] ?? sale['daily_order_no'];
          if (daily is num) maxDaily = max(maxDaily, daily.toInt());
        }
      }

      final receiptNumber = await _nextSequence(
        transaction,
        'receipt',
        maxReceipt,
      );
      final dailyOrderNumber = await _nextSequence(
        transaction,
        'daily:$businessDayId',
        maxDaily,
      );
      return ReceiptNumbers(
        receiptNumber:
            '$safePrefix-${receiptNumber.toString().padLeft(6, '0')}',
        dailyOrderNumber: dailyOrderNumber,
      );
    });
  }

  Future<int> _nextSequence(
    Transaction transaction,
    String key,
    int observedMax,
  ) async {
    final rows = await transaction.query(
      'pos_sequences',
      columns: ['last_value'],
      where: 'sequence_key = ?',
      whereArgs: [key],
      limit: 1,
    );
    final last = rows.isEmpty ? 0 : rows.first['last_value']! as int;
    final next = max(last, observedMax) + 1;
    await transaction.insert('pos_sequences', {
      'sequence_key': key,
      'last_value': next,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    return next;
  }

  Future<void> insertCartVoidLogs(List<Map<String, dynamic>> logs) async {
    if (logs.isEmpty) return;
    await db.transaction((transaction) async {
      for (final log in logs) {
        await transaction.insert('cart_void_logs', log);
      }
    });
  }

  Future<List<Map<String, dynamic>>> cartVoidLogs({
    String? businessDayId,
    String? shiftUuid,
  }) async {
    final clauses = <String>[];
    final arguments = <Object?>[];
    if (businessDayId != null) {
      clauses.add('business_day_id = ?');
      arguments.add(businessDayId);
    }
    if (shiftUuid != null) {
      clauses.add('shift_uuid = ?');
      arguments.add(shiftUuid);
    }
    final rows = await db.query(
      'cart_void_logs',
      where: clauses.isEmpty ? null : clauses.join(' AND '),
      whereArgs: clauses.isEmpty ? null : arguments,
      orderBy: 'created_at',
    );
    return rows.map(Map<String, dynamic>.from).toList();
  }

  Future<Map<String, dynamic>?> appData(String key) async {
    if ({'tenant', 'entitlements', 'receipt_settings'}.contains(key)) {
      final rows = await db.query(key, where: 'id = 1', limit: 1);
      if (rows.isEmpty || rows.first['json'] == null) return null;
      final value = jsonDecode(rows.first['json']! as String);
      return value is Map ? Map<String, dynamic>.from(value) : null;
    }
    final rows = await db.query(
      'app_data',
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final decoded = jsonDecode(rows.first['json']! as String);
    return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
  }

  Future<List<Map<String, dynamic>>> products() async {
    final rows = await db.query('products', orderBy: 'name COLLATE NOCASE');
    return rows.map((row) {
      final product = Map<String, dynamic>.from(
        jsonDecode(row['json']! as String) as Map,
      );
      if (row['image_blob'] != null) product['image_blob'] = row['image_blob'];
      return product;
    }).toList();
  }

  Future<List<Map<String, dynamic>>> lowStockProducts() async {
    final catalog = await products();
    final lowStock = <Map<String, dynamic>>[];
    for (final product in catalog) {
      if (product['is_active'] == false || product['track_inventory'] != true) {
        continue;
      }
      final reorderLevel = _nullableNumber(product['reorder_level']);
      if (reorderLevel != null &&
          _number(product['stock_qty']) <= reorderLevel) {
        lowStock.add({
          'product_id': product['id'],
          'name': product['name'],
          'sku': product['sku'],
          'stock_qty': _number(product['stock_qty']),
          'reorder_level': reorderLevel,
          'variant_id': null,
        });
      }
      for (final variant in _maps(product['variants'])) {
        if (variant['is_active'] == false) continue;
        final variantReorder = _nullableNumber(variant['reorder_level']);
        final variantStock = _nullableNumber(variant['stock_qty']);
        if (variantReorder == null ||
            variantStock == null ||
            variantStock > variantReorder) {
          continue;
        }
        lowStock.add({
          'product_id': product['id'],
          'name': '${product['name']} · ${variant['name']}',
          'sku': variant['sku'] ?? product['sku'],
          'stock_qty': variantStock,
          'reorder_level': variantReorder,
          'variant_id': variant['id'],
        });
      }
    }
    lowStock.sort((a, b) {
      final aGap = _number(a['stock_qty']) - _number(a['reorder_level']);
      final bGap = _number(b['stock_qty']) - _number(b['reorder_level']);
      return aGap.compareTo(bGap);
    });
    return lowStock;
  }

  Future<Map<String, dynamic>> estimatedProfitSummary({
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    final start = startDate == null
        ? null
        : DateTime(
            startDate.year,
            startDate.month,
            startDate.day,
          ).toUtc().toIso8601String();
    final end = endDate == null
        ? null
        : DateTime(
            endDate.year,
            endDate.month,
            endDate.day,
            23,
            59,
            59,
            999,
          ).toUtc().toIso8601String();
    final clauses = <String>[];
    final whereArgs = <Object?>[];
    if (start != null) {
      clauses.add('created_at >= ?');
      whereArgs.add(start);
    }
    if (end != null) {
      clauses.add('created_at <= ?');
      whereArgs.add(end);
    }
    final receiptRows = await db.query(
      'receipts',
      columns: ['client_sale_id', 'receipt_json', 'created_at'],
      where: clauses.isEmpty ? null : clauses.join(' AND '),
      whereArgs: whereArgs.isEmpty ? null : whereArgs,
    );
    final refunds = <String, Map<String, double>>{};
    final refundRows = await db.rawQuery('''
      SELECT r.original_sale_id, i.sale_item_id,
             SUM(i.quantity) AS quantity,
             SUM(i.refund_amount_centavos) AS amount_centavos
      FROM sale_refund_items i
      JOIN sale_refunds r ON r.id = i.refund_id
      GROUP BY r.original_sale_id, i.sale_item_id
    ''');
    for (final row in refundRows) {
      refunds['${row['original_sale_id']}:${row['sale_item_id']}'] = {
        'quantity': _number(row['quantity']),
        'amount_centavos': _number(row['amount_centavos']),
      };
    }
    var trackedRevenue = 0;
    var cogs = 0;
    var uncostedRevenue = 0;
    var uncostedLineCount = 0;
    var trackedLines = 0;
    for (final receiptRow in receiptRows) {
      final decoded = jsonDecode(receiptRow['receipt_json']! as String);
      if (decoded is! Map) continue;
      final root = Map<String, dynamic>.from(decoded);
      final rawSale = root['sale'];
      final sale = rawSale is Map ? Map<String, dynamic>.from(rawSale) : root;
      if ('${sale['status'] ?? root['status'] ?? ''}'.toLowerCase() !=
          'completed') {
        continue;
      }
      final saleId = '${receiptRow['client_sale_id']}';
      final saleItems = await db.query(
        'sale_items',
        where: 'sale_id = ?',
        whereArgs: [saleId],
        orderBy: 'line_index',
      );
      for (final saleItem in saleItems) {
        final itemId = '${saleItem['id']}';
        final itemJson = jsonDecode(saleItem['json']! as String);
        final item = itemJson is Map
            ? Map<String, dynamic>.from(itemJson)
            : <String, dynamic>{};
        final refund =
            refunds['$saleId:${item['uuid'] ?? itemId.split(':').last}'];
        final quantity = _number(item['quantity']);
        final quantityRefunded = refund?['quantity'] ?? 0;
        final remainingQuantity = max(0.0, quantity - quantityRefunded);
        final lineNet = saleItem['net_centavos']! as int;
        final refundedAmount = refund?['amount_centavos']?.round() ?? 0;
        final remainingRevenue = max(0, lineNet - refundedAmount);
        if (saleItem['unit_cost_centavos'] is int) {
          trackedRevenue += remainingRevenue;
          cogs += (remainingQuantity * (saleItem['unit_cost_centavos']! as int))
              .round();
          trackedLines++;
        } else {
          uncostedRevenue += remainingRevenue;
          uncostedLineCount++;
        }
      }
    }
    final profit = trackedRevenue - cogs;
    return {
      'tracked_cost_net_revenue_centavos': trackedRevenue,
      'cogs_centavos': cogs,
      'estimated_profit_centavos': profit,
      'margin_percent': trackedRevenue == 0
          ? 0.0
          : profit * 100 / trackedRevenue,
      'uncosted_revenue_centavos': uncostedRevenue,
      'uncosted_line_count': uncostedLineCount,
      'tracked_line_count': trackedLines,
    };
  }

  Future<List<Map<String, dynamic>>> categories() async {
    final rows = await db.query(
      'categories',
      orderBy: 'sort_order, name COLLATE NOCASE',
    );
    return rows.map((row) {
      final category = Map<String, dynamic>.from(
        jsonDecode(row['json']! as String) as Map,
      );
      final color = row['color'];
      if (color is String && color.trim().isNotEmpty) {
        category['color'] = color.trim();
      } else {
        category['color'] = _optionalText(category['color']);
      }
      return category;
    }).toList();
  }

  Future<Map<String, dynamic>> saveCategory(Map<String, dynamic> input) async {
    final name = '${input['name'] ?? ''}'.trim();
    if (name.isEmpty) throw ArgumentError.value(name, 'name', 'Required');
    final sortOrder = input['sort_order'] is num
        ? (input['sort_order'] as num).toInt()
        : int.tryParse('${input['sort_order'] ?? ''}') ?? 0;
    return db.transaction((transaction) async {
      final requestedId = input['id'];
      final id = requestedId is int
          ? requestedId
          : await _nextId(transaction, 'categories');
      final rows = await transaction.query(
        'categories',
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      final existing = rows.isEmpty
          ? <String, dynamic>{}
          : Map<String, dynamic>.from(
              jsonDecode(rows.first['json']! as String) as Map,
            );
      final category = <String, dynamic>{
        ...existing,
        ...input,
        'id': id,
        'client_uuid':
            existing['client_uuid'] ??
            input['client_uuid'] ??
            const Uuid().v4(),
        'name': name,
        'slug': existing['slug'] ?? _slugify(name, id),
        'sort_order': sortOrder,
      };
      final rawColor = input.containsKey('color')
          ? input['color']
          : existing['color'];
      final color = rawColor is String && rawColor.trim().isNotEmpty
          ? rawColor.trim()
          : null;
      category['color'] = color;
      await transaction.insert('categories', {
        'id': id,
        'name': name,
        'slug': category['slug'],
        'sort_order': sortOrder,
        'color': color,
        'json': jsonEncode(category),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      return category;
    });
  }

  Future<void> deleteCategory(int categoryId) async {
    await db.transaction((transaction) async {
      final rows = await transaction.query(
        'products',
        where: 'category_id = ?',
        whereArgs: [categoryId],
      );
      for (final row in rows) {
        final product = Map<String, dynamic>.from(
          jsonDecode(row['json']! as String) as Map,
        );
        if (product['is_active'] != false) {
          throw StateError(
            'Reassign or deactivate active products before deleting this category.',
          );
        }
        product['category_id'] = null;
        await transaction.update(
          'products',
          {'category_id': null, 'json': jsonEncode(product)},
          where: 'id = ?',
          whereArgs: [row['id']],
        );
      }
      await transaction.delete(
        'categories',
        where: 'id = ?',
        whereArgs: [categoryId],
      );
    });
  }

  Future<List<Map<String, dynamic>>> staff() async {
    final rows = await db.query('staff', orderBy: 'name COLLATE NOCASE');
    return rows
        .map(
          (row) => Map<String, dynamic>.from(
            jsonDecode(row['json']! as String) as Map,
          ),
        )
        .toList();
  }

  Future<Map<String, dynamic>> saveStaff(
    Map<String, dynamic> input, {
    String? pin,
  }) async {
    final name = '${input['name'] ?? ''}'.trim();
    final role = '${input['role'] ?? ''}';
    if (name.isEmpty) throw ArgumentError.value(name, 'name', 'Required');
    if (!{'owner', 'manager', 'cashier'}.contains(role)) {
      throw ArgumentError.value(role, 'role', 'Unsupported staff role');
    }
    if (pin != null && !RegExp(r'^\d{4,6}$').hasMatch(pin)) {
      throw ArgumentError('PIN must be 4 to 6 digits.');
    }
    return db.transaction((transaction) async {
      final requestedId = _intOrNull(input['id']);
      final id = requestedId ?? await _nextId(transaction, 'staff');
      final rows = await transaction.query(
        'staff',
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      final existing = rows.isEmpty
          ? <String, dynamic>{}
          : Map<String, dynamic>.from(
              jsonDecode(rows.first['json']! as String) as Map,
            );
      if (rows.isEmpty && pin == null) {
        throw ArgumentError('A PIN is required when adding staff.');
      }
      final pinVerifierValue = pin == null
          ? existing['offline_verifier']
          : _newOfflineVerifier(pin);
      final candidate = <String, dynamic>{
        ...existing,
        ...input,
        'id': id,
        'client_uuid':
            existing['client_uuid'] ??
            input['client_uuid'] ??
            const Uuid().v4(),
        'name': name,
        'role': role,
        'is_active': input['is_active'] != false,
        'offline_verifier': pinVerifierValue,
      }..remove('pin');

      final allRows = await transaction.query('staff');
      final staffList =
          allRows
              .where((row) => row['id'] != id)
              .map(
                (row) => Map<String, dynamic>.from(
                  jsonDecode(row['json']! as String) as Map,
                ),
              )
              .toList()
            ..add(candidate);
      final hasActiveOwnerWithPin = staffList.any(
        (member) =>
            _isOwnerRole(member['role']) &&
            member['is_active'] != false &&
            _hasOfflineVerifier(member['offline_verifier']),
      );
      if (!hasActiveOwnerWithPin) {
        throw StateError(
          'At least one active Owner with a valid PIN must remain on this device.',
        );
      }

      await transaction.insert('staff', {
        'id': id,
        'name': name,
        'role': role,
        'offline_verifier': pinVerifierValue == null
            ? null
            : jsonEncode(pinVerifierValue),
        'json': jsonEncode(candidate),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      return candidate;
    });
  }

  Future<Map<String, dynamic>> saveProduct(
    Map<String, dynamic> input, {
    Map<String, dynamic>? performedBy,
  }) async {
    final name = '${input['name'] ?? ''}'.trim();
    final price = _number(input['selling_price']);
    final rawCost = input['cost_price'];
    final cost = rawCost == null || '$rawCost'.trim().isEmpty
        ? null
        : _number(rawCost);
    final rawReorderLevel = input['reorder_level'];
    final reorderLevel =
        rawReorderLevel == null || '$rawReorderLevel'.trim().isEmpty
        ? null
        : _number(rawReorderLevel);
    if (name.isEmpty) throw ArgumentError.value(name, 'name', 'Required');
    if (!price.isFinite || price < 0) {
      throw ArgumentError.value(price, 'selling_price', 'Must be non-negative');
    }
    if (cost != null && (!cost.isFinite || cost < 0)) {
      throw ArgumentError.value(cost, 'cost_price', 'Must be non-negative');
    }
    if (reorderLevel != null && (!reorderLevel.isFinite || reorderLevel < 0)) {
      throw ArgumentError.value(
        reorderLevel,
        'reorder_level',
        'Must be non-negative',
      );
    }
    return db.transaction((transaction) async {
      final requestedId = input['id'];
      final id = requestedId is int
          ? requestedId
          : await _nextId(transaction, 'products');
      final rows = await transaction.query(
        'products',
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      final existing = rows.isEmpty
          ? <String, dynamic>{}
          : Map<String, dynamic>.from(
              jsonDecode(rows.first['json']! as String) as Map,
            );
      final isNew = rows.isEmpty;
      final willBeActive = input['is_active'] != false;
      if (isNew && willBeActive) {
        await _guardFreeSkuLimit(transaction);
      }
      final categoryId = _intOrNull(input['category_id']);
      if (categoryId != null) {
        final category = await transaction.query(
          'categories',
          columns: ['id'],
          where: 'id = ?',
          whereArgs: [categoryId],
          limit: 1,
        );
        if (category.isEmpty) {
          throw StateError('Selected category was not found.');
        }
      }
      final currentStock = isNew
          ? _number(input['stock_qty'])
          : _number(existing['stock_qty']);
      if (!currentStock.isFinite || currentStock < 0) {
        throw ArgumentError.value(
          currentStock,
          'stock_qty',
          'Must be non-negative',
        );
      }
      if (!isNew && input['stock_qty'] != null) {
        final requestedStock = _number(input['stock_qty']);
        if ((requestedStock - currentStock).abs() > 0.000001) {
          throw StateError(
            'Use Stock-In & Adjustments to change product stock.',
          );
        }
      }
      final product = <String, dynamic>{
        ...existing,
        ...input,
        'id': id,
        'client_uuid':
            existing['client_uuid'] ??
            input['client_uuid'] ??
            const Uuid().v4(),
        'name': name,
        'category_id': categoryId,
        'sku': _optionalText(input['sku']),
        'barcode': _optionalText(input['barcode']),
        'selling_price': price,
        'cost_price': input.containsKey('cost_price')
            ? cost
            : existing['cost_price'],
        'reorder_level': input.containsKey('reorder_level')
            ? reorderLevel
            : existing['reorder_level'],
        'stock_qty': currentStock.toStringAsFixed(2),
        'tax_category': input['tax_category'] ?? 'standard',
        'track_inventory': input['track_inventory'] != false,
        'is_active': input['is_active'] != false,
        'variants': _normalizeVariants(
          input['variants'] ?? existing['variants'],
        ),
      };
      product.remove('image_blob');
      final categoryIdValue = product['category_id'];
      await transaction.insert('products', {
        'id': id,
        'category_id': categoryIdValue,
        'name': name,
        'sku': product['sku'],
        'barcode': product['barcode'],
        'stock_qty': currentStock,
        'selling_price': price,
        'cost_price_centavos': product['cost_price'] is num
            ? ((product['cost_price'] as num) * 100).round()
            : null,
        'reorder_level': product['reorder_level'],
        'image_blob': rows.isEmpty ? null : rows.first['image_blob'],
        'json': jsonEncode(product),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      if (isNew && product['track_inventory'] == true && currentStock > 0) {
        await _insertStockMovement(
          transaction,
          product: product,
          movementType: 'stock_in',
          qtyChange: currentStock,
          qtyBefore: 0,
          qtyAfter: currentStock,
          unitCost: cost,
          reason: 'Opening stock',
          performedBy: performedBy,
        );
      }
      return product;
    });
  }

  Future<int> commitCsvProductRows(
    List<Map<String, dynamic>> rows, {
    required Map<String, dynamic> performedBy,
  }) async {
    if (rows.isEmpty) throw StateError('There are no products to import.');
    return db.transaction((transaction) async {
      if (!await _verifiedProInTransaction(transaction)) {
        throw ProTierRequiredException(
          'CSV bulk product import requires CA-POS Pro.',
        );
      }
      var changedCount = 0;
      for (final row in rows) {
        final name = '${row['name'] ?? ''}'.trim();
        final priceCentavos = row['selling_price_centavos'];
        final stockAfter = _number(row['stock_qty']);
        if (name.isEmpty ||
            priceCentavos is! int ||
            priceCentavos <= 0 ||
            !stockAfter.isFinite ||
            stockAfter < 0 ||
            row['track_inventory'] is! bool ||
            row['sc_pwd_eligible'] is! bool) {
          throw StateError(
            'CSV row ${row['row_number']} changed after preview; import was rolled back.',
          );
        }
        final currentProducts = await transaction.query(
          'products',
          columns: ['id', 'sku', 'barcode', 'name'],
        );
        final sku = _optionalText(row['sku'])?.toLowerCase();
        final barcode = _optionalText(row['barcode'])?.toLowerCase();
        final matchingProducts = currentProducts.where((product) {
          final productSku = _optionalText(product['sku'])?.toLowerCase();
          final productBarcode = _optionalText(product['barcode'])
              ?.toLowerCase();
          final productName = '${product['name']}'.trim().toLowerCase();
          return (sku != null && productSku == sku) ||
              (barcode != null && productBarcode == barcode) ||
              (sku == null && productName == name.toLowerCase());
        }).toList();
        final matchingIds = matchingProducts
            .map((product) => product['id'])
            .toSet();
        if (matchingIds.length > 1 ||
            (matchingIds.isNotEmpty &&
                matchingIds.single != row['existing_product_id']) ||
            (matchingIds.isEmpty && row['existing_product_id'] != null)) {
          throw StateError(
            'CSV row ${row['row_number']} no longer matches the catalog; preview the file again.',
          );
        }
        final categoryName = _optionalText(row['category']);
        int? categoryId;
        if (categoryName != null) {
          final categories = await transaction.query(
            'categories',
            columns: ['id'],
            where: 'name = ? COLLATE NOCASE',
            whereArgs: [categoryName],
            limit: 1,
          );
          if (categories.isEmpty) {
            throw StateError(
              'CSV row ${row['row_number']} references a category that no longer exists.',
            );
          }
          categoryId = categories.first['id'] as int;
        }

        final existingId = row['existing_product_id'];
        final existingRows = existingId is int
            ? await transaction.query(
                'products',
                where: 'id = ?',
                whereArgs: [existingId],
                limit: 1,
              )
            : <Map<String, Object?>>[];
        final isExisting = existingRows.isNotEmpty;
        if (row['update_existing'] == true && !isExisting) {
          throw StateError(
            'CSV row ${row['row_number']} matched product no longer available.',
          );
        }
        final existing = isExisting
            ? Map<String, dynamic>.from(
                jsonDecode(existingRows.first['json']! as String) as Map,
              )
            : <String, dynamic>{};
        final id = isExisting
            ? existingId as int
            : await _nextId(transaction, 'products');
        final stockBefore = isExisting ? _number(existing['stock_qty']) : 0.0;
        final importedCost = row['cost_price_centavos'];
        final costPrice = row['cost_price_provided'] == true
            ? importedCost is int
                  ? importedCost / 100
                  : null
            : existing['cost_price'];
        final reorderLevel = row['reorder_level_provided'] == true
            ? row['reorder_level']
            : existing['reorder_level'];
        final product = <String, dynamic>{
          ...existing,
          'id': id,
          'client_uuid': existing['client_uuid'] ?? const Uuid().v4(),
          'name': name,
          'category_id': categoryId,
          'sku': _optionalText(row['sku']),
          'barcode': _optionalText(row['barcode']),
          'selling_price': priceCentavos / 100,
          'cost_price': costPrice,
          'reorder_level': reorderLevel,
          'stock_qty': stockAfter.toStringAsFixed(2),
          'track_inventory': row['track_inventory'] == true,
          'sc_pwd_eligible': row['sc_pwd_eligible'] == true,
          'is_active': existing['is_active'] != false,
          'tax_category': existing['tax_category'] ?? 'standard',
          'variants': _normalizeVariants(
            row['variants'] ?? existing['variants'],
          ),
        };
        await transaction.insert('products', {
          'id': id,
          'category_id': categoryId,
          'name': name,
          'sku': product['sku'],
          'barcode': product['barcode'],
          'stock_qty': stockAfter,
          'selling_price': priceCentavos / 100,
          'cost_price_centavos': row['cost_price_provided'] == true
              ? importedCost
              : existing['cost_price'] is num
              ? ((existing['cost_price'] as num) * 100).round()
              : null,
          'reorder_level': reorderLevel,
          'json': jsonEncode(product),
        }, conflictAlgorithm: ConflictAlgorithm.replace);

        final stockChanged = (stockBefore - stockAfter).abs() > 0.000001;
        if (isExisting
            ? stockChanged
            : product['track_inventory'] == true && stockAfter > 0) {
          final isAddition = stockAfter >= stockBefore;
          await _insertStockMovement(
            transaction,
            product: product,
            movementType: isAddition ? 'adjustment_add' : 'adjustment_sub',
            qtyChange: stockAfter - stockBefore,
            qtyBefore: stockBefore,
            qtyAfter: stockAfter,
            reason: isExisting
                ? 'CSV bulk import stock adjustment'
                : 'CSV bulk import opening stock',
            performedBy: performedBy,
          );
        }
        changedCount++;
      }
      return changedCount;
    });
  }

  Future<Map<String, dynamic>> deactivateProduct(int productId) async {
    return db.transaction((transaction) async {
      final rows = await transaction.query(
        'products',
        where: 'id = ?',
        whereArgs: [productId],
        limit: 1,
      );
      if (rows.isEmpty) throw StateError('Product was not found.');
      final product = Map<String, dynamic>.from(
        jsonDecode(rows.first['json']! as String) as Map,
      )..['is_active'] = false;
      await transaction.update(
        'products',
        {'json': jsonEncode(product)},
        where: 'id = ?',
        whereArgs: [productId],
      );
      return product;
    });
  }

  Future<Map<String, dynamic>?> singleton(String table) async {
    if (!{'business_day', 'current_shift', 'loyalty_program'}.contains(table)) {
      throw ArgumentError.value(
        table,
        'table',
        'Not an allowed singleton table',
      );
    }
    final rows = await db.query(table, where: 'id = 1', limit: 1);
    if (rows.isEmpty || rows.first['json'] == null) return null;
    return Map<String, dynamic>.from(
      jsonDecode(rows.first['json']! as String) as Map,
    );
  }

  String _businessDayStoreKey(String storeUuid) => 'business_day:$storeUuid';

  Future<Map<String, dynamic>?> businessDayForStore(String? storeUuid) async {
    if (storeUuid == null || storeUuid.isEmpty) {
      return singleton('business_day');
    }
    return appData(_businessDayStoreKey(storeUuid));
  }

  Future<void> setBusinessDayForStore(
    String? storeUuid,
    Map<String, dynamic>? value,
  ) async {
    if (storeUuid == null || storeUuid.isEmpty) {
      await setSingleton('business_day', value);
      return;
    }
    await db.insert('app_data', {
      'key': _businessDayStoreKey(storeUuid),
      'json': jsonEncode(value),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  static Future<void> _registerShift(
    DatabaseExecutor database,
    Map<String, dynamic> shift,
  ) async {
    final id = '${shift['uuid'] ?? shift['shift_id'] ?? ''}';
    if (id.isEmpty) throw ArgumentError('Shift UUID is required.');
    final status = '${shift['status'] ?? 'open'}'.toUpperCase();
    if (status != 'OPEN' && status != 'CLOSED') {
      throw ArgumentError.value(status, 'status', 'Must be OPEN or CLOSED.');
    }
    final openingCents = _moneyToCents(
      shift['opening_float'] ?? shift['opening_cash'] ?? 0,
    );
    if (openingCents < 0) {
      throw ArgumentError.value(openingCents, 'opening_float_cents');
    }
    final existing = await database.query(
      'shifts',
      where: 'shift_id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (existing.isNotEmpty) {
      final row = existing.first;
      if (row['opening_float_cents'] != openingCents) {
        throw PosShiftException(
          PosShiftErrorCode.openingFloatAlreadyRecorded,
          'Opening float for this shift cannot be replaced.',
        );
      }
      if (row['status'] == 'CLOSED' && status != 'CLOSED') {
        throw PosShiftException(
          PosShiftErrorCode.shiftNotOpen,
          'A closed shift cannot be reopened.',
        );
      }
      return;
    }
    final zSnapshot =
        shift['z_snapshot_json'] ??
        (status == 'CLOSED' ? jsonEncode(shift['z_snapshot'] ?? shift) : null);
    await database.insert('shifts', {
      'shift_id': id,
      'status': status,
      'opening_float_cents': openingCents,
      'opening_float_event_key': 'shift:$id:opening_float',
      'opened_at': shift['opened_at'] ?? shift['started_at'],
      'opened_by_user_id': (shift['opened_by_user_id'] ?? shift['cashier_id'])
          ?.toString(),
      'opened_by_role': shift['opened_by_role'] ?? shift['cashier_role'],
      'closed_at': shift['closed_at'],
      'closed_by_user_id': shift['closed_by_user_id']?.toString(),
      'closed_by_role': shift['closed_by_role'],
      'z_snapshot_json': zSnapshot,
    });
    if (status == 'OPEN' && openingCents > 0) {
      await _insertDrawerMovement(
        database,
        eventKey: 'shift:$id:opening_float',
        shiftId: id,
        movementType: 'OPENING_FLOAT',
        amountCentavos: openingCents,
        sourceType: 'SHIFT',
        sourceId: id,
        createdAt: (shift['opened_at'] ?? shift['started_at'])?.toString(),
      );
    }
  }

  static Future<int> _insertDrawerMovement(
    DatabaseExecutor database, {
    required String eventKey,
    required String shiftId,
    required String movementType,
    required int amountCentavos,
    required String sourceType,
    required String sourceId,
    String? authorizedByUserId,
    String? authorizedByRole,
    String? reason,
    String? createdAt,
    ConflictAlgorithm conflictAlgorithm = ConflictAlgorithm.abort,
  }) => database.insert('drawer_movements', {
    'event_key': eventKey,
    'shift_id': shiftId,
    'movement_type': movementType,
    'amount_centavos': amountCentavos,
    'source_type': sourceType,
    'source_id': sourceId,
    'authorized_by_user_id': authorizedByUserId,
    'authorized_by_role': authorizedByRole,
    'reason': reason,
    'created_at': createdAt ?? DateTime.now().toUtc().toIso8601String(),
  }, conflictAlgorithm: conflictAlgorithm);

  static Future<int> _insertLoyaltyTransaction(
    DatabaseExecutor database, {
    required String eventKey,
    required String customerId,
    required String transactionType,
    required int pointsDelta,
    required int balanceAfter,
    String? saleId,
    String? refundId,
    String? authorizedByUserId,
    String? authorizedByRole,
    String? reason,
    required String createdAt,
  }) => database.insert('loyalty_transactions', {
    'event_key': eventKey,
    'customer_id': customerId,
    'sale_id': saleId,
    'refund_id': refundId,
    'transaction_type': transactionType,
    'points_delta': pointsDelta,
    'balance_after': balanceAfter,
    'authorized_by_user_id': authorizedByUserId,
    'authorized_by_role': authorizedByRole,
    'reason': reason,
    'created_at': createdAt,
  }, conflictAlgorithm: ConflictAlgorithm.abort);

  static Future<Map<String, dynamic>> _loyaltySettings(
    DatabaseExecutor database,
  ) async {
    final rows = await database.query(
      'store_settings',
      columns: ['json'],
      where: 'id = 1',
      limit: 1,
    );
    if (rows.isEmpty) return const <String, dynamic>{};
    final decoded = jsonDecode(rows.first['json']! as String);
    return decoded is Map ? Map<String, dynamic>.from(decoded) : const {};
  }

  Future<bool> recordPettyCashMovement({
    required String pettyCashId,
    required String shiftId,
    required int amountCentavos,
    required PosPettyCashMovementType movementType,
    required String reason,
    required Map<String, dynamic> authorizedBy,
  }) async {
    final normalizedId = pettyCashId.trim();
    final normalizedReason = reason.trim();
    final userId = authorizedBy['id']?.toString().trim() ?? '';
    final role = authorizedBy['role']?.toString().trim().toLowerCase() ?? '';
    if (normalizedId.isEmpty || shiftId.trim().isEmpty) {
      throw PosPettyCashException(
        PosPettyCashErrorCode.invalidAuthorization,
        'Petty cash and shift IDs are required.',
      );
    }
    if (amountCentavos <= 0) {
      throw PosPettyCashException(
        PosPettyCashErrorCode.invalidAmount,
        'Petty cash amount must be greater than zero.',
      );
    }
    if (normalizedReason.isEmpty) {
      throw PosPettyCashException(
        PosPettyCashErrorCode.invalidReason,
        'A reason is required for petty cash movements.',
      );
    }
    if (userId.isEmpty ||
        !{'owner', 'manager', 'tenant_admin'}.contains(role)) {
      throw PosPettyCashException(
        PosPettyCashErrorCode.invalidAuthorization,
        'Verified Owner or Manager authorization is required.',
      );
    }

    final isCashIn = movementType == PosPettyCashMovementType.cashIn;
    final direction = isCashIn ? 'in' : 'out';
    final eventKey = 'petty_cash:$normalizedId:$direction';
    final ledgerType = isCashIn ? 'PETTY_CASH_IN' : 'PETTY_CASH_OUT';
    return db.transaction((transaction) async {
      final existing = await transaction.query(
        'drawer_movements',
        columns: ['id'],
        where: 'event_key = ?',
        whereArgs: [eventKey],
        limit: 1,
      );
      if (existing.isNotEmpty) return false;

      final shifts = await transaction.query(
        'shifts',
        columns: ['status'],
        where: 'shift_id = ?',
        whereArgs: [shiftId],
        limit: 1,
      );
      if (shifts.isEmpty) {
        throw PosPettyCashException(
          PosPettyCashErrorCode.shiftNotFound,
          'Shift was not found.',
        );
      }
      if (shifts.single['status'] != 'OPEN') {
        throw PosPettyCashException(
          PosPettyCashErrorCode.shiftNotOpen,
          'Petty cash can only be recorded on an open shift.',
        );
      }
      if (!isCashIn) {
        final balanceRows = await transaction.rawQuery(
          'SELECT COALESCE(SUM(amount_centavos), 0) AS balance '
          'FROM drawer_movements WHERE shift_id = ?',
          [shiftId],
        );
        final balance = Sqflite.firstIntValue(balanceRows) ?? 0;
        if (amountCentavos > balance) {
          throw PosPettyCashException(
            PosPettyCashErrorCode.insufficientDrawerCash,
            'Cash-out amount exceeds the expected drawer cash.',
          );
        }
      }

      final inserted = await _insertDrawerMovement(
        transaction,
        eventKey: eventKey,
        shiftId: shiftId,
        movementType: ledgerType,
        amountCentavos: isCashIn ? amountCentavos : -amountCentavos,
        sourceType: 'PETTY_CASH',
        sourceId: normalizedId,
        authorizedByUserId: userId,
        authorizedByRole: role,
        reason: normalizedReason,
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
      return inserted != 0;
    });
  }

  Future<void> setSingleton(String table, Map<String, dynamic>? value) async {
    if (!{'business_day', 'current_shift'}.contains(table)) {
      throw ArgumentError.value(table, 'table', 'Not a writable state table');
    }
    await db.transaction((transaction) async {
      await transaction.insert(table, {
        'id': 1,
        if (table == 'current_shift') 'uuid': value?['uuid'],
        'json': value == null ? null : jsonEncode(value),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      if (table == 'current_shift' && value != null) {
        await _registerShift(transaction, value);
      }
    });
  }

  Future<Map<String, dynamic>> closeShift({
    required String shiftId,
    required int countedCashCents,
    required Object closedByUserId,
    required String closedByRole,
    DateTime? closedAt,
  }) async {
    if (shiftId.isEmpty || countedCashCents < 0 || closedByRole.isEmpty) {
      throw ArgumentError('Shift, cash count, and closing role are required.');
    }
    return db.transaction((transaction) async {
      final shifts = await transaction.query(
        'shifts',
        where: 'shift_id = ?',
        whereArgs: [shiftId],
        limit: 1,
      );
      if (shifts.isEmpty) {
        throw PosShiftException(
          PosShiftErrorCode.shiftNotFound,
          'Shift was not found.',
        );
      }
      final shift = shifts.first;
      if (shift['status'] != 'OPEN') {
        throw PosShiftException(
          PosShiftErrorCode.shiftAlreadyClosed,
          'Shift is already closed.',
        );
      }
      final openingFloatCents = shift['opening_float_cents']! as int;
      final receipts = await transaction.query(
        'receipts',
        where: 'shift_id = ?',
        whereArgs: [shiftId],
      );
      var completedCount = 0;
      var voidedCount = 0;
      var completedSalesCents = 0;
      var voidedSalesCents = 0;
      var cashSalesCents = 0;
      var gcashSalesCents = 0;
      var mayaSalesCents = 0;
      var taxableSalesCentavos = 0;
      var vatExemptSalesCentavos = 0;
      var zeroRatedSalesCentavos = 0;
      var vatAmountCentavos = 0;
      var seniorPwdDiscountCentavos = 0;
      var accountantReviewRequired = false;
      final taxRegimeSales = <String, int>{};
      for (final row in receipts) {
        final root = jsonDecode(row['receipt_json']! as String);
        if (root is! Map) continue;
        final saleValue = root['sale'];
        final sale = saleValue is Map ? saleValue : root;
        final status = '${sale['status'] ?? root['status'] ?? ''}';
        final receipt = Map<String, dynamic>.from(root);
        final taxSnapshot = receipt['tax_snapshot'] is Map
            ? Map<String, dynamic>.from(receipt['tax_snapshot'] as Map)
            : receipt;
        final regime =
            '${sale['tax_regime'] ?? receipt['tax_regime'] ?? taxSnapshot['tax_regime'] ?? 'VAT_REGISTERED'}';
        final totalCents = _moneyToCents(sale['grand_total'] ?? 0);
        if (status == 'completed') {
          completedCount++;
          completedSalesCents += totalCents;
          taxRegimeSales[regime] = (taxRegimeSales[regime] ?? 0) + 1;
          taxableSalesCentavos += _integerOrCents(
            sale['taxable_sales_centavos'],
            taxSnapshot['taxable_sales_total'] ?? 0,
          );
          vatExemptSalesCentavos += _integerOrCents(
            sale['vat_exempt_centavos'] ??
                taxSnapshot['vat_exempt_sales_total'],
            0,
          );
          zeroRatedSalesCentavos += _integerOrCents(
            sale['zero_rated_centavos'],
            taxSnapshot['zero_rated_sales_total'] ?? 0,
          );
          vatAmountCentavos += _integerOrCents(
            sale['vat_amount_centavos'],
            taxSnapshot['vat_amount'] ?? 0,
          );
          seniorPwdDiscountCentavos += _integerOrCents(
            sale['sc_pwd_discount_centavos'],
            taxSnapshot['senior_pwd_discount_amount'] ?? 0,
          );
          accountantReviewRequired |=
              sale['accountant_review_required'] == true ||
              taxSnapshot['accountant_review_required'] == true;
          final payments = sale['payments'];
          if (payments is List) {
            for (final payment in payments.whereType<Map>()) {
              final method = '${payment['method'] ?? ''}'.toLowerCase();
              final amountCents = _moneyToCents(payment['amount'] ?? 0);
              switch (method) {
                case 'cash':
                  final tendered = _moneyToCents(
                    payment['amount_tendered'] ?? payment['amount'] ?? 0,
                  );
                  final change = _moneyToCents(payment['change_amount'] ?? 0);
                  cashSalesCents += (tendered - change)
                      .clamp(0, 1 << 62)
                      .toInt();
                case 'gcash':
                  gcashSalesCents += amountCents;
                case 'maya':
                  mayaSalesCents += amountCents;
              }
            }
          }
        } else if (status == 'voided') {
          voidedCount++;
          voidedSalesCents += totalCents;
        }
      }
      final drawerRows = await transaction.rawQuery(
        'SELECT movement_type, COALESCE(SUM(amount_centavos), 0) AS total '
        'FROM drawer_movements WHERE shift_id = ? GROUP BY movement_type',
        [shiftId],
      );
      final drawerTotals = <String, int>{
        for (final row in drawerRows)
          '${row['movement_type']}': row['total']! as int,
      };
      final openingFloatCentavos =
          drawerTotals['OPENING_FLOAT'] ?? openingFloatCents;
      final cashSalesInCentavos = drawerTotals['SALE_CASH_IN'] ?? 0;
      final voidCashOutCentavos = -(drawerTotals['VOID_CASH_OUT'] ?? 0);
      final refundCashOutCentavos = -(drawerTotals['REFUND_CASH_OUT'] ?? 0);
      final pettyCashInCentavos = drawerTotals['PETTY_CASH_IN'] ?? 0;
      final pettyCashOutCentavos = -(drawerTotals['PETTY_CASH_OUT'] ?? 0);
      final expectedCashCents = drawerTotals.values.fold<int>(
        0,
        (sum, total) => sum + total,
      );
      final varianceCents = countedCashCents - expectedCashCents;
      final closed = (closedAt ?? DateTime.now()).toUtc().toIso8601String();
      final snapshot = <String, dynamic>{
        'shift_id': shiftId,
        'opening_float_cents': openingFloatCents,
        'completed_sales_count': completedCount,
        'completed_sales_total_cents': completedSalesCents,
        'voided_sales_count': voidedCount,
        'voided_sales_total_cents': voidedSalesCents,
        'cash_sales_cents': cashSalesCents,
        'gcash_sales_cents': gcashSalesCents,
        'maya_sales_cents': mayaSalesCents,
        'tax_regime_sales': taxRegimeSales,
        'taxableSalesCentavos': taxableSalesCentavos,
        'vatExemptSalesCentavos': vatExemptSalesCentavos,
        'zeroRatedSalesCentavos': zeroRatedSalesCentavos,
        'vatAmountCentavos': vatAmountCentavos,
        'seniorPwdDiscountCentavos': seniorPwdDiscountCentavos,
        'accountantReviewRequired': accountantReviewRequired,
        'expected_cash_cents': expectedCashCents,
        'openingFloatCentavos': openingFloatCentavos,
        'cashSalesInCentavos': cashSalesInCentavos,
        'voidCashOutCentavos': voidCashOutCentavos,
        'refundCashOutCentavos': refundCashOutCentavos,
        'pettyCashInCentavos': pettyCashInCentavos,
        'pettyCashOutCentavos': pettyCashOutCentavos,
        'expectedCashCentavos': expectedCashCents,
        'counted_cash_cents': countedCashCents,
        'variance_cents': varianceCents,
        'closed_at': closed,
        'closed_by_user_id': closedByUserId,
        'closed_by_role': closedByRole,
      };
      final changed = await transaction.update(
        'shifts',
        {
          'status': 'CLOSED',
          'closed_at': closed,
          'closed_by_user_id': '$closedByUserId',
          'closed_by_role': closedByRole,
          'z_snapshot_json': jsonEncode(snapshot),
        },
        where: "shift_id = ? AND status = 'OPEN'",
        whereArgs: [shiftId],
      );
      if (changed != 1) {
        throw PosShiftException(
          PosShiftErrorCode.shiftAlreadyClosed,
          'Shift is already closed.',
        );
      }
      final currentRows = await transaction.query(
        'current_shift',
        columns: ['uuid'],
        where: 'id = 1',
        limit: 1,
      );
      if (currentRows.isNotEmpty && currentRows.first['uuid'] == shiftId) {
        await transaction.update('current_shift', {
          'uuid': null,
          'json': null,
        }, where: 'id = 1');
      }
      final dayRows = await transaction.query(
        'business_day',
        columns: ['json'],
        where: 'id = 1',
        limit: 1,
      );
      if (dayRows.isNotEmpty && dayRows.first['json'] is String) {
        final decoded = jsonDecode(dayRows.first['json']! as String);
        if (decoded is Map) {
          final day = Map<String, dynamic>.from(decoded);
          final history = day['closed_shifts'] is List
              ? List<Map<String, dynamic>>.from(
                  (day['closed_shifts'] as List).whereType<Map>().map(
                    (value) => Map<String, dynamic>.from(value),
                  ),
                )
              : <Map<String, dynamic>>[];
          history.removeWhere((value) => '${value['uuid'] ?? ''}' == shiftId);
          history.add({
            'uuid': shiftId,
            'status': 'closed',
            'opening_cash': openingFloatCents / 100,
            'cash_sales_total': cashSalesCents / 100,
            'expected_cash': expectedCashCents / 100,
            'actual_cash': countedCashCents / 100,
            'pettyCashInCentavos': pettyCashInCentavos,
            'pettyCashOutCentavos': pettyCashOutCentavos,
            'closed_at': closed,
            'closed_by_user_id': closedByUserId,
            'closed_by_role': closedByRole,
            'z_snapshot_json': jsonEncode(snapshot),
          });
          day['closed_shifts'] = history;
          await transaction.update('business_day', {
            'json': jsonEncode(day),
          }, where: 'id = 1');
        }
      }
      return snapshot;
    });
  }

  Future<Map<String, dynamic>?> productById(int id) async {
    final rows = await db.query(
      'products',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final product = Map<String, dynamic>.from(
      jsonDecode(rows.first['json']! as String) as Map,
    );
    if (rows.first['image_blob'] != null) {
      product['image_blob'] = rows.first['image_blob'];
    }
    return product;
  }

  Future<void> deductStock(
    Map<int, double> quantities, {
    bool allowNegativeStock = true,
  }) async {
    await db.transaction((transaction) async {
      await _adjustInventory(
        transaction,
        quantities,
        multiplier: -1,
        allowNegativeStock: allowNegativeStock,
      );
    });
  }

  Future<void> restoreStock(Map<int, double> quantities) async {
    await db.transaction((transaction) async {
      await _adjustInventory(transaction, quantities, multiplier: 1);
    });
  }

  Future<Map<String, dynamic>> adjustStock({
    required int productId,
    required String movementType,
    required double quantity,
    required Map<String, dynamic> performedBy,
    double? unitCost,
    String? batchNumber,
    String? expiryDate,
    String? reason,
  }) async {
    const movementTypes = {
      'stock_in',
      'adjustment_add',
      'adjustment_sub',
      'damage_loss',
    };
    if (!movementTypes.contains(movementType)) {
      throw ArgumentError.value(movementType, 'movementType');
    }
    if (!quantity.isFinite || quantity <= 0) {
      throw ArgumentError.value(quantity, 'quantity', 'Must be greater than 0');
    }
    if (unitCost != null && (!unitCost.isFinite || unitCost < 0)) {
      throw ArgumentError.value(unitCost, 'unitCost', 'Must be non-negative');
    }
    return db.transaction((transaction) async {
      final rows = await transaction.query(
        'products',
        where: 'id = ?',
        whereArgs: [productId],
        limit: 1,
      );
      if (rows.isEmpty) throw StateError('Product was not found.');
      final product = Map<String, dynamic>.from(
        jsonDecode(rows.first['json']! as String) as Map,
      );
      if (product['track_inventory'] != true) {
        throw StateError('Inventory tracking is disabled for this product.');
      }
      final isAddition =
          movementType == 'stock_in' || movementType == 'adjustment_add';
      final qtyChange = isAddition ? quantity : -quantity;
      final qtyBefore = _number(product['stock_qty']);
      final qtyAfter = qtyBefore + qtyChange;
      if (!qtyAfter.isFinite) {
        throw StateError('Invalid resulting stock value.');
      }
      final settingsRows = await transaction.query(
        'store_settings',
        columns: ['json'],
        where: 'id = 1',
        limit: 1,
      );
      final settings = settingsRows.isEmpty
          ? <String, dynamic>{}
          : Map<String, dynamic>.from(
              jsonDecode(settingsRows.first['json']! as String) as Map,
            );
      if (qtyAfter < -0.000001 &&
          _boolValue(settings['allow_negative_stock'], fallback: true) ==
              false) {
        throw StateError('This adjustment would make stock negative.');
      }

      final batch = <String, dynamic>{
        'batch_number': _optionalText(batchNumber),
        'expiry_date': _optionalText(expiryDate),
        'qty_change': qtyChange,
        'qty_after': qtyAfter,
      };
      final hasBatch =
          batch['batch_number'] != null || batch['expiry_date'] != null;
      product['stock_qty'] = qtyAfter.toStringAsFixed(2);
      if (hasBatch) {
        final batches = product['active_batches'] is List
            ? List<Map<String, dynamic>>.from(
                (product['active_batches'] as List).whereType<Map>().map(
                  (value) => Map<String, dynamic>.from(value),
                ),
              )
            : <Map<String, dynamic>>[];
        batches.add(batch);
        product['active_batches'] = batches;
      }
      await transaction.update(
        'products',
        {'stock_qty': qtyAfter, 'json': jsonEncode(product)},
        where: 'id = ?',
        whereArgs: [productId],
      );
      if (hasBatch) {
        await transaction.insert('product_batches', {
          'product_id': productId,
          'batch_number': batch['batch_number'],
          'expiry_date': batch['expiry_date'],
          'qty_change': qtyChange,
          'qty_after': qtyAfter,
          'json': jsonEncode(batch),
        });
      }
      return _insertStockMovement(
        transaction,
        product: product,
        movementType: movementType,
        qtyChange: qtyChange,
        qtyBefore: qtyBefore,
        qtyAfter: qtyAfter,
        unitCost: unitCost,
        batchNumber: batch['batch_number'] as String?,
        expiryDate: batch['expiry_date'] as String?,
        reason: _optionalText(reason),
        performedBy: performedBy,
      );
    });
  }

  Future<List<Map<String, dynamic>>> stockMovements({
    int? productId,
    String? movementType,
  }) async {
    final clauses = <String>[];
    final arguments = <Object?>[];
    if (productId != null) {
      clauses.add('product_id = ?');
      arguments.add(productId);
    }
    if (movementType != null && movementType.isNotEmpty) {
      clauses.add('movement_type = ?');
      arguments.add(movementType);
    }
    final rows = await db.query(
      'stock_movements',
      where: clauses.isEmpty ? null : clauses.join(' AND '),
      whereArgs: clauses.isEmpty ? null : arguments,
      orderBy: 'created_at DESC',
    );
    return rows.map(Map<String, dynamic>.from).toList();
  }

  Future<void> upsertLoyaltyCustomer(Map<String, dynamic> customer) async {
    await db.insert('loyalty_customers', {
      'id': customer['id'],
      'name': customer['name'] ?? '',
      'phone': customer['phone'] ?? '',
      'stamps_balance': customer['stamps_balance'] ?? 0,
      'json': jsonEncode(customer),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<List<Map<String, dynamic>>> pointsCustomers({String? search}) async {
    final trimmed = search?.trim() ?? '';
    final rows = await db.query(
      'customers',
      where: trimmed.isEmpty
          ? null
          : 'name LIKE ? OR phone LIKE ? OR member_code LIKE ?',
      whereArgs: trimmed.isEmpty
          ? null
          : ['%$trimmed%', '$trimmed%', '$trimmed%'],
      orderBy: 'name COLLATE NOCASE',
    );
    return rows.map(Map<String, dynamic>.from).toList();
  }

  Future<List<Map<String, dynamic>>> pendingLoyaltyPointTransactions() async =>
      db.rawQuery('''
        SELECT t.event_key, t.customer_id, t.sale_id, t.refund_id,
               t.transaction_type, t.points_delta, t.balance_after,
               t.authorized_by_user_id, t.authorized_by_role, t.reason,
               c.name AS customer_name, c.phone AS customer_phone
        FROM loyalty_transaction_sync s
        JOIN loyalty_transactions t ON t.event_key = s.event_key
        LEFT JOIN customers c ON c.id = t.customer_id
        WHERE s.status = 'pending'
          AND (
            t.sale_id IS NULL OR NOT EXISTS (
              SELECT 1 FROM offline_sales_queue q
              WHERE q.client_sale_id = t.sale_id AND q.status = 'pending'
            )
          )
        ORDER BY t.id
      ''');

  Future<void> markLoyaltyPointTransactionsSynced(
    Iterable<String> eventKeys,
  ) async {
    for (final eventKey in eventKeys) {
      final normalized = eventKey.trim();
      if (normalized.isEmpty) continue;
      await db.update(
        'loyalty_transaction_sync',
        {'status': 'synced'},
        where: "event_key = ? AND status = 'pending'",
        whereArgs: [normalized],
      );
    }
  }

  Future<Map<String, dynamic>> savePointsCustomer({
    String? id,
    required String name,
    String? phone,
    String? memberCode,
  }) async {
    final trimmedName = name.trim();
    final trimmedPhone = _optionalText(phone);
    final trimmedCode = _optionalText(memberCode);
    if (trimmedName.isEmpty) throw ArgumentError('Customer name is required.');
    final now = DateTime.now().toUtc().toIso8601String();
    return db.transaction((transaction) async {
      final customerId = id?.trim().isNotEmpty == true
          ? id!.trim()
          : const Uuid().v4();
      final existing = await transaction.query(
        'customers',
        where: 'id = ?',
        whereArgs: [customerId],
        limit: 1,
      );
      final createdAt = existing.isEmpty
          ? now
          : '${existing.first['created_at']}';
      final customer = <String, dynamic>{
        'id': customerId,
        'name': trimmedName,
        'phone': trimmedPhone,
        'member_code': trimmedCode,
        'points_balance': existing.isEmpty
            ? 0
            : existing.first['points_balance'],
        'created_at': createdAt,
        'updated_at': now,
      };
      if (existing.isEmpty) {
        await transaction.insert(
          'customers',
          customer,
          conflictAlgorithm: ConflictAlgorithm.abort,
        );
      } else {
        await transaction.update(
          'customers',
          customer,
          where: 'id = ?',
          whereArgs: [customerId],
        );
      }
      return customer;
    });
  }

  Future<Map<String, dynamic>> adjustCustomerLoyaltyPoints({
    required String customerId,
    required String adjustmentId,
    required int pointsDelta,
    required Map<String, dynamic> authorizedBy,
    required String reason,
  }) async {
    final userId = authorizedBy['id']?.toString().trim() ?? '';
    final role = authorizedBy['role']?.toString().trim() ?? '';
    final trimmedReason = reason.trim();
    if (customerId.trim().isEmpty ||
        adjustmentId.trim().isEmpty ||
        pointsDelta == 0 ||
        userId.isEmpty ||
        role.isEmpty ||
        trimmedReason.isEmpty) {
      throw ArgumentError(
        'Customer, adjustment, non-zero points, verified authorizer, and reason are required.',
      );
    }
    return db.transaction((transaction) async {
      final customers = await transaction.query(
        'customers',
        where: 'id = ?',
        whereArgs: [customerId],
        limit: 1,
      );
      if (customers.isEmpty) throw StateError('Customer was not found.');
      final customer = customers.first;
      final balance = customer['points_balance']! as int;
      if (balance + pointsDelta < 0) {
        throw StateError('Points adjustment cannot make the balance negative.');
      }
      final now = DateTime.now().toUtc().toIso8601String();
      final updatedBalance = balance + pointsDelta;
      await _insertLoyaltyTransaction(
        transaction,
        eventKey: 'loyalty:adjust:${adjustmentId.trim()}',
        customerId: customerId,
        transactionType: 'MANUAL_ADJUST',
        pointsDelta: pointsDelta,
        balanceAfter: updatedBalance,
        authorizedByUserId: userId,
        authorizedByRole: role,
        reason: trimmedReason,
        createdAt: now,
      );
      await transaction.update(
        'customers',
        {'points_balance': updatedBalance, 'updated_at': now},
        where: 'id = ?',
        whereArgs: [customerId],
      );
      return {
        ...Map<String, dynamic>.from(customer),
        'points_balance': updatedBalance,
        'updated_at': now,
      };
    });
  }

  Future<void> enqueueSale({
    required String clientSaleId,
    required String shiftId,
    required Map<String, dynamic> sale,
    Map<String, dynamic>? receipt,
    Map<int, double>? inventoryQuantities,
    bool allowNegativeStock = true,
  }) async {
    if (shiftId.isEmpty) throw ArgumentError('An active shift is required.');
    final now = DateTime.now().toUtc().toIso8601String();
    final saleData = Map<String, dynamic>.from(sale);
    final payments = _paymentsWithStableIds(saleData['payments']);
    if (saleData['payments'] is List) saleData['payments'] = payments;
    if (saleData['sale_items'] is List) {
      saleData['sale_items'] = _saleItemsWithRefundAmounts(
        saleData['sale_items'],
        _moneyToCents(saleData['grand_total'] ?? 0),
      );
    }
    final receiptData = receipt == null
        ? Map<String, dynamic>.from(saleData)
        : Map<String, dynamic>.from(receipt);
    final receiptSale = receiptData['sale'];
    if (receiptSale is Map) {
      receiptData['sale'] = {
        ...Map<String, dynamic>.from(receiptSale),
        if (saleData['payments'] is List) 'payments': payments,
        if (saleData['sale_items'] is List)
          'sale_items': saleData['sale_items'],
      };
    } else if (receipt == null) {
      receiptData.addAll(saleData);
    }
    final accountingHeaders = _saleAccountingHeaders(saleData, receiptData);
    await db.transaction((transaction) async {
      final shifts = await transaction.query(
        'shifts',
        columns: ['status'],
        where: 'shift_id = ?',
        whereArgs: [shiftId],
        limit: 1,
      );
      if (shifts.isEmpty) {
        throw PosShiftException(
          PosShiftErrorCode.shiftNotFound,
          'Sale cannot be recorded because its shift was not found.',
        );
      }
      if (shifts.first['status'] != 'OPEN') {
        throw PosShiftException(
          PosShiftErrorCode.shiftNotOpen,
          'Sale cannot be recorded against a closed shift.',
        );
      }
      final saleShiftId = sale['shift_id'] ?? sale['shift_uuid'];
      if (saleShiftId != null && '$saleShiftId' != shiftId) {
        throw ArgumentError('Sale shift does not match the active shift.');
      }
      await transaction.insert('offline_sales_queue', {
        'client_sale_id': clientSaleId,
        'shift_id': shiftId,
        'sale_json': OfflineSale(clientSaleId, saleData).encode(),
        'created_at': now,
        'status': 'pending',
        ...accountingHeaders,
      }, conflictAlgorithm: ConflictAlgorithm.abort);
      await transaction.insert('receipts', {
        'client_sale_id': clientSaleId,
        'shift_id': shiftId,
        'receipt_json': OfflineSale(clientSaleId, receiptData).encode(),
        'created_at': now,
        'synced': 0,
        ...accountingHeaders,
      }, conflictAlgorithm: ConflictAlgorithm.abort);
      for (final payment in payments) {
        await transaction.insert('sale_payments', {
          'id': '${payment['payment_id']}',
          'sale_id': clientSaleId,
          'tender_method': '${payment['method']}'.toUpperCase(),
          'tendered_centavos': payment['tendered_centavos']! as int,
          'applied_centavos': payment['applied_centavos']! as int,
          'change_centavos': payment['change_centavos']! as int,
          'created_at': '${payment['paid_at'] ?? now}',
        }, conflictAlgorithm: ConflictAlgorithm.abort);
      }
      final saleItems = saleData['sale_items'];
      if (saleItems is List) {
        for (var index = 0; index < saleItems.length; index++) {
          final rawItem = saleItems[index];
          if (rawItem is! Map) continue;
          final item = Map<String, dynamic>.from(rawItem);
          final gross = _integerOrCents(
            item['gross_centavos'],
            item['line_total'] ?? item['total'] ?? 0,
          );
          await transaction.insert('sale_items', {
            'id': '$clientSaleId:${item['uuid'] ?? 'line:$index'}',
            'sale_id': clientSaleId,
            'line_index': index,
            'product_id': item['product_id']?.toString(),
            'variant_id': (item['product_variant_id'] ?? item['variant_id'])
                ?.toString(),
            'gross_centavos': gross,
            'is_open_price': item['is_open_price'] == true ? 1 : 0,
            'line_discount_centavos': _integerOrCents(
              item['line_discount_centavos'],
              0,
            ),
            'allocated_cart_discount_centavos': _integerOrCents(
              item['allocated_cart_discount_centavos'],
              0,
            ),
            'sc_pwd_discount_centavos': _integerOrCents(
              item['sc_pwd_discount_centavos'],
              0,
            ),
            'vat_exempt_centavos': _integerOrCents(
              item['vat_exempt_centavos'],
              0,
            ),
            'vat_amount_centavos': _integerOrCents(
              item['vat_amount_centavos'],
              0,
            ),
            'net_centavos': _integerOrCents(
              item['net_centavos'],
              max(
                0,
                gross -
                    _integerOrCents(item['line_discount_centavos'], 0) -
                    _integerOrCents(
                      item['allocated_cart_discount_centavos'],
                      0,
                    ),
              ),
            ),
            'unit_cost_centavos': item['unit_cost_centavos'] is num
                ? (item['unit_cost_centavos'] as num).round()
                : item['unit_cost'] is num
                ? max(0, ((item['unit_cost'] as num) * 100).round())
                : null,
            'is_sc_pwd_eligible': item['is_sc_pwd_eligible'] == true ? 1 : 0,
            'json': jsonEncode(item),
          }, conflictAlgorithm: ConflictAlgorithm.abort);
        }
      }
      final redeemPoints = _intOrNull(saleData['loyalty_redeem_points']) ?? 0;
      final customerId = _optionalText(
        saleData['loyalty_points_customer_id'] ??
            (redeemPoints > 0 ? saleData['customer_id'] : null),
      );
      if (redeemPoints < 0 || (redeemPoints > 0 && customerId == null)) {
        throw StateError(
          'A valid loyalty customer and points amount are required.',
        );
      }
      var pointsEarned = 0;
      var pointsBalanceAfter = 0;
      if (customerId != null) {
        if (!await _verifiedProInTransaction(transaction)) {
          throw ProTierRequiredException(
            'Offline Customer Loyalty Points require CA-POS Pro.',
          );
        }
        final loyaltyConfig = await _loyaltySettings(transaction);
        final loyaltyEnabled = loyaltyConfig['loyalty_enabled'] == true;
        if (redeemPoints > 0 && !loyaltyEnabled) {
          throw StateError('Loyalty points are not enabled for this store.');
        }
        final customerRows = await transaction.query(
          'customers',
          where: 'id = ?',
          whereArgs: [customerId],
          limit: 1,
        );
        if (customerRows.isEmpty) {
          throw StateError('Loyalty customer was not found.');
        }
        final customer = customerRows.first;
        var balance = customer['points_balance']! as int;
        final redeemValuePerPoint =
            _intOrNull(loyaltyConfig['loyalty_redeem_centavos_per_point']) ?? 0;
        final spendCentavosPerPoint =
            _intOrNull(loyaltyConfig['loyalty_spend_centavos_per_point']) ?? 0;
        final netTotalCentavos = _integerOrCents(
          saleData['net_centavos'],
          saleData['grand_total'] ?? 0,
        );
        final redeemedCentavos = redeemPoints * redeemValuePerPoint;
        if (redeemPoints > balance ||
            (redeemPoints > 0 &&
                (redeemValuePerPoint <= 0 ||
                    redeemedCentavos > netTotalCentavos))) {
          throw StateError('Loyalty redemption exceeds balance or sale total.');
        }
        final timestamp = DateTime.now().toUtc().toIso8601String();
        if (redeemPoints > 0) {
          balance -= redeemPoints;
          await _insertLoyaltyTransaction(
            transaction,
            eventKey: 'sale:$clientSaleId:loyalty:redeem',
            customerId: customerId,
            saleId: clientSaleId,
            transactionType: 'REDEEM',
            pointsDelta: -redeemPoints,
            balanceAfter: balance,
            createdAt: timestamp,
          );
        }
        if (loyaltyEnabled && spendCentavosPerPoint > 0) {
          pointsEarned =
              (netTotalCentavos - redeemedCentavos) ~/ spendCentavosPerPoint;
          if (pointsEarned > 0) {
            balance += pointsEarned;
            await _insertLoyaltyTransaction(
              transaction,
              eventKey: 'sale:$clientSaleId:loyalty:earn',
              customerId: customerId,
              saleId: clientSaleId,
              transactionType: 'EARN',
              pointsDelta: pointsEarned,
              balanceAfter: balance,
              createdAt: timestamp,
            );
          }
        }
        pointsBalanceAfter = balance;
        if (balance != customer['points_balance']) {
          await transaction.update(
            'customers',
            {'points_balance': balance, 'updated_at': timestamp},
            where: 'id = ?',
            whereArgs: [customerId],
          );
        }
        final pointsReceipt = {
          'customer_id': customerId,
          'customer_name': customer['name'],
          'points_earned': pointsEarned,
          'points_redeemed': redeemPoints,
          'points_balance': pointsBalanceAfter,
        };
        saleData['receipt_loyalty_points'] = pointsReceipt;
        final receiptSale = receiptData['sale'];
        receiptData['sale'] = receiptSale is Map
            ? {
                ...Map<String, dynamic>.from(receiptSale),
                ...saleData,
                'receipt_loyalty_points': pointsReceipt,
              }
            : {
                ...receiptData,
                ...saleData,
                'receipt_loyalty_points': pointsReceipt,
              };
        receiptData['receipt_loyalty_points'] = pointsReceipt;
        await transaction.update(
          'receipts',
          {'receipt_json': OfflineSale(clientSaleId, receiptData).encode()},
          where: 'client_sale_id = ?',
          whereArgs: [clientSaleId],
        );
        await transaction.update(
          'offline_sales_queue',
          {'sale_json': OfflineSale(clientSaleId, saleData).encode()},
          where: 'client_sale_id = ?',
          whereArgs: [clientSaleId],
        );
      }
      if (inventoryQuantities != null) {
        await _adjustInventory(
          transaction,
          inventoryQuantities,
          multiplier: -1,
          allowNegativeStock: allowNegativeStock,
        );
      }
      await _adjustVariantInventory(
        transaction,
        saleData['sale_items'],
        multiplier: -1,
      );
      for (final payment in payments) {
        if ('${payment['method'] ?? ''}'.toLowerCase() != 'cash') continue;
        final cashApplied = payment['cash_applied_centavos']! as int;
        if (cashApplied == 0) continue;
        final paymentId = '${payment['uuid']}';
        await _insertDrawerMovement(
          transaction,
          eventKey: 'sale:$clientSaleId:payment:$paymentId:cash_in',
          shiftId: shiftId,
          movementType: 'SALE_CASH_IN',
          amountCentavos: cashApplied,
          sourceType: 'SALE',
          sourceId: clientSaleId,
          createdAt: now,
        );
      }
    });
  }

  static Map<String, Object?> _saleAccountingHeaders(
    Map<String, dynamic> sale,
    Map<String, dynamic> receipt,
  ) {
    final store = receipt['store_settings'] is Map
        ? Map<String, dynamic>.from(receipt['store_settings'] as Map)
        : <String, dynamic>{};
    final snapshot = receipt['tax_snapshot'] is Map
        ? Map<String, dynamic>.from(receipt['tax_snapshot'] as Map)
        : <String, dynamic>{};
    final items = sale['sale_items'] is List
        ? (sale['sale_items'] as List).whereType<Map>().toList()
        : const <Map>[];
    int itemSum(String key) =>
        items.fold<int>(0, (sum, item) => sum + _integerOrCents(item[key], 0));
    final regime =
        '${sale['tax_regime'] ?? receipt['tax_regime'] ?? store['tax_regime'] ?? (store['vat_registered'] == true ? 'VAT_REGISTERED' : 'NON_VAT')}';
    return {
      'tax_regime': regime,
      'gross_centavos': _integerOrCents(
        sale['gross_centavos'],
        sale['subtotal'] ?? 0,
      ),
      'line_discount_centavos': _integerOrCents(
        sale['line_discount_centavos'],
        itemSum('line_discount_centavos'),
      ),
      'allocated_cart_discount_centavos': _integerOrCents(
        sale['allocated_cart_discount_centavos'],
        itemSum('allocated_cart_discount_centavos'),
      ),
      'sc_pwd_discount_centavos': _integerOrCents(
        sale['sc_pwd_discount_centavos'],
        itemSum('sc_pwd_discount_centavos'),
      ),
      'vat_exempt_centavos': _integerOrCents(
        sale['vat_exempt_centavos'] ?? snapshot['vat_exempt_sales_total'],
        0,
      ),
      'vat_amount_centavos': _integerOrCents(
        sale['vat_amount_centavos'] ?? snapshot['vat_amount'],
        0,
      ),
      'net_centavos': _integerOrCents(
        sale['net_centavos'],
        sale['grand_total'] ?? 0,
      ),
      'sc_pwd_id': sale['sc_pwd_id'] ?? receipt['sc_pwd_id'],
      'sc_pwd_name': sale['sc_pwd_name'] ?? receipt['sc_pwd_name'],
      'discount_authorized_by_user_id':
          sale['discount_authorized_by_user_id'] ??
          receipt['discount_authorized_by_user_id'],
      'discount_authorized_by_role':
          sale['discount_authorized_by_role'] ??
          receipt['discount_authorized_by_role'],
      'discount_reason': sale['discount_reason'] ?? receipt['discount_reason'],
    };
  }

  static List<Map<String, dynamic>> _paymentsWithStableIds(dynamic value) {
    if (value is! List) return <Map<String, dynamic>>[];
    final ids = <String>{};
    return value.whereType<Map>().map((raw) {
      final payment = Map<String, dynamic>.from(raw);
      final id =
          '${payment['payment_id'] ?? payment['uuid'] ?? const Uuid().v4()}';
      if (id.isEmpty || !ids.add(id)) {
        throw ArgumentError('Payment IDs must be stable and unique per sale.');
      }
      payment['payment_id'] = id;
      payment['uuid'] = id;
      final method = '${payment['method'] ?? 'cash'}'.toLowerCase();
      final tendered = _integerOrCents(
        payment['tendered_centavos'],
        payment['amount_tendered'] ?? payment['amount'] ?? 0,
      );
      final change = _integerOrCents(
        payment['change_centavos'],
        payment['change_amount'] ?? 0,
      );
      final applied = payment['applied_centavos'] == null
          ? (method == 'cash'
                ? tendered - change
                : _moneyToCents(payment['amount'] ?? 0))
          : _integerOrCents(payment['applied_centavos'], 0);
      if (tendered < 0 || change < 0 || applied < 0 || change > tendered) {
        throw ArgumentError('Payment amounts must be non-negative and valid.');
      }
      if (method == 'cash' && tendered - change != applied) {
        throw ArgumentError(
          'Cash tender, applied amount, and change disagree.',
        );
      }
      payment['tendered_centavos'] = tendered;
      payment['applied_centavos'] = applied;
      payment['change_centavos'] = change;
      if (method == 'cash') {
        payment['cash_applied_centavos'] = applied;
      } else {
        payment['cash_applied_centavos'] = 0;
      }
      return payment;
    }).toList();
  }

  static List<Map<String, dynamic>> _saleItemsWithRefundAmounts(
    dynamic value,
    int totalAmountCentavos,
  ) {
    if (value is! List) return <Map<String, dynamic>>[];
    final items = value
        .whereType<Map>()
        .map(Map<String, dynamic>.from)
        .toList();
    if (items.isEmpty) return items;
    final weights = items
        .map((item) => max(0, _moneyToCents(item['line_total'] ?? 0)).toInt())
        .toList();
    final weightTotal = weights.fold<int>(0, (sum, weight) => sum + weight);
    if (weightTotal == 0) {
      return [
        for (final item in items) {...item, 'refundable_amount_centavos': 0},
      ];
    }
    final allocations = <int>[];
    final remainders = <int>[];
    var allocated = 0;
    for (final weight in weights) {
      final numerator = totalAmountCentavos * weight;
      final amount = numerator ~/ weightTotal;
      allocations.add(amount);
      remainders.add(numerator % weightTotal);
      allocated += amount;
    }
    final order = List<int>.generate(items.length, (index) => index)
      ..sort((left, right) {
        final byRemainder = remainders[right].compareTo(remainders[left]);
        return byRemainder == 0 ? left.compareTo(right) : byRemainder;
      });
    for (var index = 0; index < totalAmountCentavos - allocated; index++) {
      allocations[order[index % order.length]]++;
    }
    return [
      for (var index = 0; index < items.length; index++)
        {...items[index], 'refundable_amount_centavos': allocations[index]},
    ];
  }

  Future<List<Map<String, dynamic>>> pendingSales() async {
    final rows = await db.query(
      'offline_sales_queue',
      where: 'status = ?',
      whereArgs: ['pending'],
      orderBy: 'created_at',
    );
    return rows.map((row) {
      final sale = OfflineSale.decode(
        row['client_sale_id']! as String,
        row['sale_json']! as String,
      ).payload;
      sale['client_sale_id'] = row['client_sale_id'];
      sale['shift_id'] = row['shift_id'];
      sale['_queue_operation'] = row['operation'];
      sale['_server_synced_before_void'] =
          row['server_synced_before_void'] == 1;
      return sale;
    }).toList();
  }

  Future<int> pendingCount() async =>
      Sqflite.firstIntValue(
        await db.rawQuery(
          "SELECT COUNT(*) FROM offline_sales_queue WHERE status = 'pending'",
        ),
      ) ??
      0;

  Future<void> markSynced(Map<String, dynamic> response) async {
    final sales = response['sales'];
    if (sales is List) {
      for (final row in sales.whereType<Map>()) {
        final incoming = Map<String, dynamic>.from(row);
        final id = '${incoming['client_sale_id'] ?? ''}';
        if (id.isEmpty) continue;
        await db.transaction((transaction) async {
          final existingRows = await transaction.query(
            'receipts',
            columns: ['receipt_json'],
            where: 'client_sale_id = ?',
            whereArgs: [id],
            limit: 1,
          );
          final existing = existingRows.isEmpty
              ? <String, dynamic>{}
              : Map<String, dynamic>.from(
                  jsonDecode(existingRows.first['receipt_json']! as String)
                      as Map,
                );
          final merged = {...existing, ...incoming};
          final existingSale = existing['sale'];
          final incomingSale = incoming['sale'];
          if (existingSale is Map && incomingSale is Map) {
            final mergedSale = <String, dynamic>{
              ...Map<String, dynamic>.from(existingSale),
              ...Map<String, dynamic>.from(incomingSale),
            };
            final oldPayments = existingSale['payments'];
            final newPayments = incomingSale['payments'];
            if (oldPayments is List && newPayments is List) {
              mergedSale['payments'] = _paymentsWithStableIds([
                for (var index = 0; index < newPayments.length; index++)
                  if (newPayments[index] is Map)
                    {
                      ...Map<String, dynamic>.from(newPayments[index] as Map),
                      if (index < oldPayments.length &&
                          oldPayments[index] is Map)
                        'uuid':
                            (oldPayments[index] as Map)['uuid'] ??
                            (oldPayments[index] as Map)['payment_id'],
                    },
              ]);
            } else if (oldPayments is List) {
              mergedSale['payments'] = oldPayments;
            }
            merged['sale'] = mergedSale;
          }
          await transaction.delete(
            'offline_sales_queue',
            where: 'client_sale_id = ?',
            whereArgs: [id],
          );
          await transaction.update(
            'receipts',
            {'receipt_json': OfflineSale(id, merged).encode(), 'synced': 1},
            where: 'client_sale_id = ?',
            whereArgs: [id],
          );
        });
      }
    }
    final errors = response['errors'];
    if (errors is List) {
      for (final row in errors.whereType<Map>()) {
        final id = '${row['client_sale_id'] ?? ''}';
        if (id.isEmpty) continue;
        await db.update(
          'offline_sales_queue',
          {'error': '${row['message'] ?? 'Sale sync failed.'}'},
          where: 'client_sale_id = ?',
          whereArgs: [id],
        );
      }
    }
  }

  Future<Map<String, dynamic>> voidReceipt({
    required String clientSaleId,
    required String reason,
    required Map<String, dynamic> manager,
  }) async {
    final trimmedReason = reason.trim();
    if (trimmedReason.isEmpty || trimmedReason.length > 1000) {
      throw ArgumentError.value(reason, 'reason', 'Invalid void reason');
    }
    final authorizerId = manager['id']?.toString().trim() ?? '';
    final authorizerRole = manager['role']?.toString().trim() ?? '';
    if (authorizerId.isEmpty || authorizerRole.isEmpty) {
      throw ArgumentError('Verified manager identity and role are required.');
    }
    return db.transaction((transaction) async {
      final rows = await transaction.query(
        'receipts',
        where: 'client_sale_id = ?',
        whereArgs: [clientSaleId],
        limit: 1,
      );
      if (rows.isEmpty) throw StateError('Receipt was not found.');
      final shiftId = rows.first['shift_id'] as String?;
      if (shiftId == null || shiftId.isEmpty) {
        throw PosShiftException(
          PosShiftErrorCode.legacySaleUnbound,
          'Legacy receipt has no shift binding and cannot be voided.',
        );
      }
      final shiftRows = await transaction.query(
        'shifts',
        columns: ['status'],
        where: 'shift_id = ?',
        whereArgs: [shiftId],
        limit: 1,
      );
      if (shiftRows.isEmpty) {
        throw PosShiftException(
          PosShiftErrorCode.shiftNotFound,
          'Receipt shift was not found; void is blocked.',
        );
      }
      if (shiftRows.first['status'] != 'OPEN') {
        throw PosShiftException(
          PosShiftErrorCode.shiftNotOpen,
          'Receipt belongs to a closed shift; use the controlled refund flow.',
        );
      }
      final existing = sanitizeSalePayload(
        Map<String, dynamic>.from(
          jsonDecode(rows.first['receipt_json']! as String) as Map,
        ),
      );
      final rawSale = existing['sale'];
      final sale = rawSale is Map
          ? Map<String, dynamic>.from(rawSale)
          : Map<String, dynamic>.from(existing);
      if (sale['status'] != 'completed') {
        throw StateError('Only completed sales can be voided.');
      }
      final priorRefunds = await transaction.query(
        'sale_refunds',
        columns: ['id'],
        where: 'original_sale_id = ?',
        whereArgs: [clientSaleId],
        limit: 1,
      );
      if (priorRefunds.isNotEmpty) {
        throw PosRefundException(
          PosRefundErrorCode.saleNotRefundable,
          'A refunded sale cannot be voided.',
        );
      }
      final voidedAt = DateTime.now().toUtc().toIso8601String();
      final payments = _paymentsWithStableIds(sale['payments']);
      if (sale['payments'] is List) sale['payments'] = payments;
      sale.addAll({
        'status': 'voided',
        'voided_at': voidedAt,
        'void_reason': trimmedReason,
        'voided_by_user_id': authorizerId,
        'voided_by_user_role': authorizerRole,
        'authorized_by_user_id': authorizerId,
        'authorized_by_role': authorizerRole,
        'authorized_at': voidedAt,
        'reason': trimmedReason,
        'voided_by_user': {'id': authorizerId, 'name': manager['name']},
        'inventory_restored': true,
      });
      final updated = {
        ...existing,
        'status': 'voided',
        'voided_at': voidedAt,
        'void_reason': trimmedReason,
        'voided_by_user_id': authorizerId,
        'voided_by_user_role': authorizerRole,
        'authorized_by_user_id': authorizerId,
        'authorized_by_role': authorizerRole,
        'authorized_at': voidedAt,
        'reason': trimmedReason,
        'voided_by_user': {'id': authorizerId, 'name': manager['name']},
        'inventory_restored': true,
        'sale': sale,
      };
      final items = sale['sale_items'];
      final quantities = <int, double>{};
      if (items is List) {
        for (final item in items.whereType<Map>()) {
          final id = item['product_id'];
          final quantity = _number(item['quantity']);
          if (id is int && quantity > 0) {
            quantities[id] = (quantities[id] ?? 0) + quantity;
          }
        }
      }
      await _adjustInventory(transaction, quantities, multiplier: 1);
      await _adjustVariantInventory(transaction, items, multiplier: 1);
      for (final item
          in items is List ? items.whereType<Map>() : const <Map>[]) {
        final productId = _intOrNull(item['product_id']);
        final quantity = _number(item['quantity']);
        if (productId == null || quantity <= 0) continue;
        final productRows = await transaction.query(
          'products',
          columns: ['json'],
          where: 'id = ?',
          whereArgs: [productId],
          limit: 1,
        );
        if (productRows.isEmpty) continue;
        final product = Map<String, dynamic>.from(
          jsonDecode(productRows.first['json']! as String) as Map,
        );
        if (product['track_inventory'] != true) continue;
        final stockAfter = _number(product['stock_qty']);
        await _insertStockMovement(
          transaction,
          product: product,
          movementType: 'void_restock',
          qtyChange: quantity,
          qtyBefore: stockAfter - quantity,
          qtyAfter: stockAfter,
          reason: trimmedReason,
          performedBy: manager,
          variantId: item['product_variant_id']?.toString(),
          sourceId: clientSaleId,
        );
      }

      for (final payment in payments) {
        if ('${payment['method'] ?? ''}'.toLowerCase() != 'cash') continue;
        final cashApplied = payment['cash_applied_centavos'] is int
            ? payment['cash_applied_centavos']! as int
            : _moneyToCents(
                    payment['amount_tendered'] ?? payment['amount'] ?? 0,
                  ) -
                  _moneyToCents(payment['change_amount'] ?? 0);
        if (cashApplied <= 0) continue;
        final paymentId = '${payment['uuid']}';
        await _insertDrawerMovement(
          transaction,
          eventKey: 'void:$clientSaleId:payment:$paymentId:cash_out',
          shiftId: shiftId,
          movementType: 'VOID_CASH_OUT',
          amountCentavos: -cashApplied,
          sourceType: 'VOID',
          sourceId: clientSaleId,
          authorizedByUserId: authorizerId,
          authorizedByRole: authorizerRole,
          reason: trimmedReason,
          createdAt: voidedAt,
        );
      }

      final loyaltyRows = await transaction.query(
        'loyalty_transactions',
        where: 'sale_id = ? AND transaction_type IN (?, ?)',
        whereArgs: [clientSaleId, 'EARN', 'REDEEM'],
      );
      final loyaltyBalances = <String, int>{};
      for (final loyaltyRow in loyaltyRows) {
        final customerId = '${loyaltyRow['customer_id']}';
        final pointsDelta = loyaltyRow['points_delta']! as int;
        if (pointsDelta == 0) continue;
        final transactionType = '${loyaltyRow['transaction_type']}';
        final reversalKey =
            'void:$clientSaleId:loyalty:${transactionType.toLowerCase()}_reversal';
        final currentRows = await transaction.query(
          'customers',
          columns: ['points_balance'],
          where: 'id = ?',
          whereArgs: [customerId],
          limit: 1,
        );
        if (currentRows.isEmpty) continue;
        final balanceAfter =
            (currentRows.first['points_balance']! as int) - pointsDelta;
        await _insertLoyaltyTransaction(
          transaction,
          eventKey: reversalKey,
          customerId: customerId,
          saleId: clientSaleId,
          transactionType: 'VOID_REVERSAL',
          pointsDelta: -pointsDelta,
          balanceAfter: balanceAfter,
          authorizedByUserId: authorizerId,
          authorizedByRole: authorizerRole,
          reason: trimmedReason,
          createdAt: voidedAt,
        );
        await transaction.update(
          'customers',
          {'points_balance': balanceAfter, 'updated_at': voidedAt},
          where: 'id = ?',
          whereArgs: [customerId],
        );
        loyaltyBalances[customerId] = balanceAfter;
      }
      final receiptLoyalty = sale['receipt_loyalty_points'];
      final customerId =
          '${sale['loyalty_points_customer_id'] ?? sale['customer_id'] ?? ''}';
      if (receiptLoyalty is Map && loyaltyBalances.containsKey(customerId)) {
        sale['receipt_loyalty_points'] = {
          ...Map<String, dynamic>.from(receiptLoyalty),
          'points_balance': loyaltyBalances[customerId],
          'void_reversed': true,
        };
        updated['sale'] = sale;
      }

      final queueRows = await transaction.query(
        'offline_sales_queue',
        columns: ['client_sale_id'],
        where: 'client_sale_id = ?',
        whereArgs: [clientSaleId],
        limit: 1,
      );
      final wasSynced = rows.first['synced'] == 1;
      final now = DateTime.now().toUtc().toIso8601String();
      if (queueRows.isEmpty) {
        await transaction.insert('offline_sales_queue', {
          'client_sale_id': clientSaleId,
          'shift_id': shiftId,
          'sale_json': OfflineSale(clientSaleId, sale).encode(),
          'created_at': now,
          'status': 'pending',
          'operation': 'void',
          'server_synced_before_void': wasSynced ? 1 : 0,
        });
      } else {
        await transaction.update(
          'offline_sales_queue',
          {
            'sale_json': OfflineSale(clientSaleId, sale).encode(),
            'status': 'pending',
            'error': null,
            'operation': 'void',
            'server_synced_before_void': wasSynced ? 1 : 0,
          },
          where: 'client_sale_id = ?',
          whereArgs: [clientSaleId],
        );
      }
      await transaction.update(
        'receipts',
        {
          'receipt_json': OfflineSale(clientSaleId, updated).encode(),
          'synced': 0,
        },
        where: 'client_sale_id = ?',
        whereArgs: [clientSaleId],
      );
      return sanitizeSalePayload(updated);
    });
  }

  Future<Map<String, dynamic>> createSaleRefund({
    required String refundId,
    required String originalSaleId,
    required String refundShiftId,
    required String reason,
    required Map<String, dynamic> authorizedBy,
    required List<Map<String, dynamic>> items,
    required List<Map<String, dynamic>> settlements,
    DateTime? createdAt,
  }) async {
    final trimmedReason = reason.trim();
    final userId = authorizedBy['id']?.toString().trim() ?? '';
    final role = authorizedBy['role']?.toString().trim() ?? '';
    if (refundId.isEmpty ||
        originalSaleId.isEmpty ||
        refundShiftId.isEmpty ||
        trimmedReason.isEmpty ||
        userId.isEmpty ||
        role.isEmpty ||
        items.isEmpty ||
        settlements.isEmpty) {
      throw PosRefundException(
        PosRefundErrorCode.invalidRefund,
        'Refund ID, shift, reason, verified user, items, and settlement are required.',
      );
    }

    return db.transaction((transaction) async {
      final duplicate = await transaction.query(
        'sale_refunds',
        where: 'id = ?',
        whereArgs: [refundId],
        limit: 1,
      );
      if (duplicate.isNotEmpty) {
        throw PosRefundException(
          PosRefundErrorCode.invalidRefund,
          'This refund ID has already been used.',
        );
      }
      final shifts = await transaction.query(
        'shifts',
        columns: ['status'],
        where: 'shift_id = ?',
        whereArgs: [refundShiftId],
        limit: 1,
      );
      if (shifts.isEmpty) {
        throw PosRefundException(
          PosRefundErrorCode.shiftNotFound,
          'Refund shift was not found.',
        );
      }
      if (shifts.first['status'] != 'OPEN') {
        throw PosRefundException(
          PosRefundErrorCode.shiftNotOpen,
          'Refunds can only be recorded into an open shift.',
        );
      }
      final receipts = await transaction.query(
        'receipts',
        columns: ['receipt_json'],
        where: 'client_sale_id = ?',
        whereArgs: [originalSaleId],
        limit: 1,
      );
      if (receipts.isEmpty) {
        throw PosRefundException(
          PosRefundErrorCode.saleNotFound,
          'Original sale was not found.',
        );
      }
      final receipt = Map<String, dynamic>.from(
        jsonDecode(receipts.first['receipt_json']! as String) as Map,
      );
      final rawSale = receipt['sale'];
      final sale = rawSale is Map
          ? Map<String, dynamic>.from(rawSale)
          : receipt;
      if (sale['status'] != 'completed') {
        throw PosRefundException(
          PosRefundErrorCode.saleNotRefundable,
          'Only completed, non-voided sales can be refunded.',
        );
      }
      final saleItems = sale['sale_items'];
      if (saleItems is! List) {
        throw PosRefundException(
          PosRefundErrorCode.invalidRefund,
          'Sale has no refund-eligible line items.',
        );
      }
      final normalizedLines = _saleItemsWithRefundAmounts(
        saleItems,
        _moneyToCents(sale['grand_total'] ?? 0),
      );
      final originalLines = <String, Map<String, dynamic>>{};
      for (var index = 0; index < normalizedLines.length; index++) {
        final line = normalizedLines[index];
        final id = '${line['uuid'] ?? line['id'] ?? 'line-$index'}';
        originalLines[id] = line;
      }
      final previousRefunds = await transaction.query(
        'sale_refunds',
        where: 'original_sale_id = ?',
        whereArgs: [originalSaleId],
      );
      final previouslyRefundedCents = previousRefunds.fold<int>(
        0,
        (sum, row) => sum + (row['total_refund_centavos']! as int),
      );
      final saleTotalCents = _moneyToCents(sale['grand_total'] ?? 0);
      if (saleTotalCents <= 0 || previouslyRefundedCents >= saleTotalCents) {
        throw PosRefundException(
          PosRefundErrorCode.overRefund,
          'No refundable sale amount remains.',
        );
      }
      final refundLines = <Map<String, dynamic>>[];
      var totalRefundCents = 0;
      final seenLineIds = <String>{};
      for (final request in items) {
        final saleItemId = '${request['saleItemId'] ?? ''}';
        final line = originalLines[saleItemId];
        final quantity = _number(request['quantity']);
        final amountCents = _intOrNull(request['refundAmountCentavos']) ?? 0;
        final disposition = '${request['stockDisposition'] ?? 'RESTOCK'}'
            .toUpperCase();
        if (line == null ||
            !seenLineIds.add(saleItemId) ||
            !quantity.isFinite ||
            quantity <= 0 ||
            amountCents <= 0 ||
            !{'RESTOCK', 'DAMAGED'}.contains(disposition)) {
          throw PosRefundException(
            PosRefundErrorCode.invalidRefund,
            'Refund line is invalid.',
          );
        }
        final originalQuantity = _number(line['quantity']);
        final originalAmountCents =
            _intOrNull(line['refundable_amount_centavos']) ??
            _moneyToCents(line['line_total'] ?? 0);
        final already = await transaction.rawQuery(
          '''
          SELECT COALESCE(SUM(i.quantity), 0) AS quantity,
                 COALESCE(SUM(i.refund_amount_centavos), 0) AS amount
          FROM sale_refund_items i
          JOIN sale_refunds r ON r.id = i.refund_id
          WHERE r.original_sale_id = ? AND i.sale_item_id = ?
          ''',
          [originalSaleId, saleItemId],
        );
        final refundedQuantity = _number(already.first['quantity']);
        final refundedAmount = already.first['amount']! as int;
        final remainingQuantity = originalQuantity - refundedQuantity;
        final remainingAmount = originalAmountCents - refundedAmount;
        final maxByQuantity = remainingQuantity <= 0
            ? 0
            : (remainingAmount * quantity / remainingQuantity).round();
        if (quantity > remainingQuantity + 0.000001 ||
            amountCents > remainingAmount ||
            amountCents > maxByQuantity) {
          throw PosRefundException(
            PosRefundErrorCode.overRefund,
            'Refund exceeds the remaining quantity or amount for a sale line.',
          );
        }
        final productId = line['product_id'];
        final isOpenPrice = line['is_open_price'] == true || productId == null;
        if (productId == null && !isOpenPrice) {
          throw PosRefundException(
            PosRefundErrorCode.invalidRefund,
            'Refund line has no product ID.',
          );
        }
        final refundLine = <String, dynamic>{
          'sale_item_id': saleItemId,
          'product_id': productId?.toString(),
          'variant_id': line['product_variant_id']?.toString(),
          'quantity': quantity,
          'refund_amount_centavos': amountCents,
          'stock_disposition': disposition,
          'is_open_price': isOpenPrice ? 1 : 0,
        };
        refundLines.add(refundLine);
        totalRefundCents += amountCents;
      }
      final remainingSaleAmount = saleTotalCents - previouslyRefundedCents;
      if (totalRefundCents > remainingSaleAmount) {
        throw PosRefundException(
          PosRefundErrorCode.overRefund,
          'Refund exceeds the remaining refundable sale amount.',
        );
      }
      final settlementIds = <String>{};
      var settlementTotal = 0;
      final settlementRows = <Map<String, dynamic>>[];
      for (final request in settlements) {
        final id = '${request['id'] ?? ''}';
        final method = '${request['method'] ?? ''}'.trim().toUpperCase();
        final amount = _intOrNull(request['amountCentavos']) ?? 0;
        final state = '${request['state'] ?? 'CONFIRMED'}'.toUpperCase();
        if (id.isEmpty ||
            !settlementIds.add(id) ||
            method.isEmpty ||
            amount <= 0 ||
            !{'PENDING', 'CONFIRMED'}.contains(state)) {
          throw PosRefundException(
            PosRefundErrorCode.invalidRefund,
            'Refund settlement is invalid.',
          );
        }
        settlementTotal += amount;
        settlementRows.add({
          'id': id,
          'refund_method': method,
          'amount_centavos': amount,
          'settlement_state': state,
        });
      }
      if (settlementTotal != totalRefundCents) {
        throw PosRefundException(
          PosRefundErrorCode.invalidRefund,
          'Refund settlements must exactly equal the refund amount.',
        );
      }
      final timestamp = (createdAt ?? DateTime.now()).toUtc().toIso8601String();
      await transaction.insert('sale_refunds', {
        'id': refundId,
        'original_sale_id': originalSaleId,
        'refund_shift_id': refundShiftId,
        'total_refund_centavos': totalRefundCents,
        'reason': trimmedReason,
        'authorized_by_user_id': userId,
        'authorized_by_role': role,
        'created_at': timestamp,
      });
      for (final line in refundLines) {
        await transaction.insert('sale_refund_items', {
          'refund_id': refundId,
          ...line,
        });
        if (line['product_id'] != null) {
          await _applyRefundStock(
            transaction,
            productId: line['product_id']! as String,
            variantId: line['variant_id'] as String?,
            quantity: line['quantity']! as double,
            disposition: line['stock_disposition']! as String,
            reason: trimmedReason,
            authorizedBy: authorizedBy,
            sourceId: refundId,
          );
        }
      }
      for (final settlement in settlementRows) {
        final settlementId = settlement['id']! as String;
        final state = settlement['settlement_state']! as String;
        await transaction.insert('refund_settlements', {
          ...settlement,
          'refund_id': refundId,
          'confirmed_at': state == 'CONFIRMED' ? timestamp : null,
          'created_at': timestamp,
        });
        if (settlement['refund_method'] == 'CASH' && state == 'CONFIRMED') {
          await _insertDrawerMovement(
            transaction,
            eventKey: 'refund:$refundId:settlement:$settlementId:cash_out',
            shiftId: refundShiftId,
            movementType: 'REFUND_CASH_OUT',
            amountCentavos: -(settlement['amount_centavos']! as int),
            sourceType: 'REFUND',
            sourceId: refundId,
            authorizedByUserId: userId,
            authorizedByRole: role,
            reason: trimmedReason,
            createdAt: timestamp,
          );
        }
      }
      final customerId = _optionalText(
        sale['loyalty_points_customer_id'] ?? sale['customer_id'],
      );
      if (customerId != null && saleTotalCents > 0) {
        final earnRows = await transaction.query(
          'loyalty_transactions',
          columns: ['points_delta'],
          where: 'sale_id = ? AND transaction_type = ?',
          whereArgs: [originalSaleId, 'EARN'],
        );
        final earnedPoints = earnRows.fold<int>(
          0,
          (sum, row) => sum + max(0, row['points_delta']! as int),
        );
        if (earnedPoints > 0) {
          final clawbackRows = await transaction.query(
            'loyalty_transactions',
            columns: ['points_delta'],
            where: 'sale_id = ? AND transaction_type = ?',
            whereArgs: [originalSaleId, 'REFUND_CLAWBACK'],
          );
          final alreadyClawedBack = clawbackRows.fold<int>(
            0,
            (sum, row) => sum + -(row['points_delta']! as int),
          );
          final remainingEarned = max(0, earnedPoints - alreadyClawedBack);
          final proportional =
              (earnedPoints * totalRefundCents) ~/ saleTotalCents;
          final customerRows = await transaction.query(
            'customers',
            columns: ['points_balance'],
            where: 'id = ?',
            whereArgs: [customerId],
            limit: 1,
          );
          if (customerRows.isNotEmpty) {
            final currentBalance = customerRows.first['points_balance']! as int;
            final clawback = min(
              min(proportional, remainingEarned),
              max(0, currentBalance),
            );
            if (clawback > 0) {
              final balanceAfter = currentBalance - clawback;
              await _insertLoyaltyTransaction(
                transaction,
                eventKey: 'refund:$refundId:loyalty:clawback',
                customerId: customerId,
                saleId: originalSaleId,
                refundId: refundId,
                transactionType: 'REFUND_CLAWBACK',
                pointsDelta: -clawback,
                balanceAfter: balanceAfter,
                authorizedByUserId: userId,
                authorizedByRole: role,
                reason: trimmedReason,
                createdAt: timestamp,
              );
              await transaction.update(
                'customers',
                {'points_balance': balanceAfter, 'updated_at': timestamp},
                where: 'id = ?',
                whereArgs: [customerId],
              );
            }
          }
        }
      }
      return {
        'refund_id': refundId,
        'original_sale_id': originalSaleId,
        'refund_shift_id': refundShiftId,
        'total_refund_centavos': totalRefundCents,
        'authorized_by_user_id': userId,
        'authorized_by_role': role,
        'reason': trimmedReason,
        'created_at': timestamp,
        'items': refundLines,
        'settlements': settlementRows,
      };
    });
  }

  Future<List<Map<String, dynamic>>> refundableSaleLines(
    String originalSaleId,
  ) async {
    final rows = await db.query(
      'receipts',
      columns: ['receipt_json'],
      where: 'client_sale_id = ?',
      whereArgs: [originalSaleId],
      limit: 1,
    );
    if (rows.isEmpty) return <Map<String, dynamic>>[];
    final root = jsonDecode(rows.first['receipt_json']! as String);
    if (root is! Map) return <Map<String, dynamic>>[];
    final receipt = Map<String, dynamic>.from(root);
    final rawSale = receipt['sale'];
    final sale = rawSale is Map ? rawSale : receipt;
    final items = sale['sale_items'];
    if (items is! List) return <Map<String, dynamic>>[];
    final normalized = _saleItemsWithRefundAmounts(
      items,
      _moneyToCents(sale['grand_total'] ?? 0),
    );
    final result = <Map<String, dynamic>>[];
    for (var index = 0; index < normalized.length; index++) {
      final item = normalized[index];
      final itemId = '${item['uuid'] ?? item['id'] ?? 'line-$index'}';
      final refunded = await db.rawQuery(
        '''
        SELECT COALESCE(SUM(i.quantity), 0) AS quantity,
               COALESCE(SUM(i.refund_amount_centavos), 0) AS amount
        FROM sale_refund_items i
        JOIN sale_refunds r ON r.id = i.refund_id
        WHERE r.original_sale_id = ? AND i.sale_item_id = ?
        ''',
        [originalSaleId, itemId],
      );
      final remainingQuantity =
          _number(item['quantity']) - _number(refunded.first['quantity']);
      final amount =
          (_intOrNull(item['refundable_amount_centavos']) ?? 0) -
          (refunded.first['amount']! as int);
      if (remainingQuantity <= 0.000001 || amount <= 0) continue;
      result.add({
        ...item,
        'saleItemId': itemId,
        'quantity': remainingQuantity,
        'line_total': amount / 100,
        'remaining_amount_centavos': amount,
      });
    }
    return result;
  }

  Future<Map<String, dynamic>> confirmRefundSettlement({
    required String settlementId,
    DateTime? confirmedAt,
  }) async {
    if (settlementId.isEmpty) {
      throw ArgumentError.value(settlementId, 'settlementId');
    }
    return db.transaction((transaction) async {
      final rows = await transaction.rawQuery(
        '''
        SELECT s.*, r.refund_shift_id, r.id AS parent_refund_id
        FROM refund_settlements s
        JOIN sale_refunds r ON r.id = s.refund_id
        WHERE s.id = ?
        ''',
        [settlementId],
      );
      if (rows.isEmpty) {
        throw PosRefundException(
          PosRefundErrorCode.settlementNotFound,
          'Refund settlement was not found.',
        );
      }
      final settlement = Map<String, dynamic>.from(rows.first);
      if (settlement['settlement_state'] == 'CONFIRMED') return settlement;
      final shiftId = settlement['refund_shift_id']! as String;
      final shifts = await transaction.query(
        'shifts',
        columns: ['status'],
        where: 'shift_id = ?',
        whereArgs: [shiftId],
        limit: 1,
      );
      if (settlement['refund_method'] == 'CASH' &&
          (shifts.isEmpty || shifts.first['status'] != 'OPEN')) {
        throw PosRefundException(
          shifts.isEmpty
              ? PosRefundErrorCode.shiftNotFound
              : PosRefundErrorCode.shiftNotOpen,
          'Pending cash refund must be confirmed while its refund shift is open.',
        );
      }
      final timestamp = (confirmedAt ?? DateTime.now())
          .toUtc()
          .toIso8601String();
      final changed = await transaction.update(
        'refund_settlements',
        {'settlement_state': 'CONFIRMED', 'confirmed_at': timestamp},
        where: "id = ? AND settlement_state = 'PENDING'",
        whereArgs: [settlementId],
      );
      if (changed != 1) {
        final refreshed = await transaction.query(
          'refund_settlements',
          where: 'id = ?',
          whereArgs: [settlementId],
        );
        return Map<String, dynamic>.from(refreshed.single);
      }
      if (settlement['refund_method'] == 'CASH') {
        final refundId = settlement['parent_refund_id']! as String;
        final refundRows = await transaction.query(
          'sale_refunds',
          columns: ['authorized_by_user_id', 'authorized_by_role', 'reason'],
          where: 'id = ?',
          whereArgs: [refundId],
          limit: 1,
        );
        final refund = refundRows.single;
        await _insertDrawerMovement(
          transaction,
          eventKey: 'refund:$refundId:settlement:$settlementId:cash_out',
          shiftId: shiftId,
          movementType: 'REFUND_CASH_OUT',
          amountCentavos: -(settlement['amount_centavos']! as int),
          sourceType: 'REFUND',
          sourceId: refundId,
          authorizedByUserId: refund['authorized_by_user_id']! as String,
          authorizedByRole: refund['authorized_by_role']! as String,
          reason: refund['reason']! as String,
          createdAt: timestamp,
        );
      }
      return {
        ...settlement,
        'settlement_state': 'CONFIRMED',
        'confirmed_at': timestamp,
      };
    });
  }

  Future<List<Map<String, dynamic>>> pendingRefundSettlements(
    String originalSaleId,
  ) async {
    final rows = await db.rawQuery(
      '''
      SELECT s.*, r.original_sale_id, r.refund_shift_id
      FROM refund_settlements s
      JOIN sale_refunds r ON r.id = s.refund_id
      WHERE r.original_sale_id = ? AND s.settlement_state = 'PENDING'
      ORDER BY s.created_at
      ''',
      [originalSaleId],
    );
    return rows.map(Map<String, dynamic>.from).toList();
  }

  Future<int> drawerBalanceCentavos(String shiftId) async =>
      Sqflite.firstIntValue(
        await db.rawQuery(
          'SELECT COALESCE(SUM(amount_centavos), 0) FROM drawer_movements WHERE shift_id = ?',
          [shiftId],
        ),
      ) ??
      0;

  Future<Map<String, int>> drawerSummaryCentavos(String shiftId) async {
    final movements = await drawerMovements(shiftId);
    final totals = <String, int>{};
    var expectedCashCentavos = 0;
    for (final movement in movements) {
      final type = '${movement['movement_type']}';
      final amount = movement['amount_centavos']! as int;
      totals[type] = (totals[type] ?? 0) + amount;
      expectedCashCentavos += amount;
    }
    return {
      'openingFloatCentavos': totals['OPENING_FLOAT'] ?? 0,
      'cashSalesInCentavos': totals['SALE_CASH_IN'] ?? 0,
      'voidCashOutCentavos': -(totals['VOID_CASH_OUT'] ?? 0),
      'refundCashOutCentavos': -(totals['REFUND_CASH_OUT'] ?? 0),
      'pettyCashInCentavos': totals['PETTY_CASH_IN'] ?? 0,
      'pettyCashOutCentavos': -(totals['PETTY_CASH_OUT'] ?? 0),
      'expectedCashCentavos': expectedCashCentavos,
    };
  }

  Future<List<Map<String, dynamic>>> drawerMovements(String shiftId) async =>
      (await db.query(
        'drawer_movements',
        where: 'shift_id = ?',
        whereArgs: [shiftId],
        orderBy: 'id',
      )).map(Map<String, dynamic>.from).toList();

  Future<void> _applyRefundStock(
    Transaction transaction, {
    required String productId,
    required String? variantId,
    required double quantity,
    required String disposition,
    required String reason,
    required Map<String, dynamic> authorizedBy,
    required String sourceId,
  }) async {
    final id = _intOrNull(productId);
    if (id == null) {
      throw PosRefundException(
        PosRefundErrorCode.invalidRefund,
        'Refund product ID is invalid.',
      );
    }
    final rows = await transaction.query(
      'products',
      columns: ['json'],
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) {
      throw StateError('Refund product $id is missing from local catalog.');
    }
    final product = Map<String, dynamic>.from(
      jsonDecode(rows.first['json']! as String) as Map,
    );
    if (product['track_inventory'] != true) return;
    final before = _number(product['stock_qty']);
    var after = before;
    if (disposition == 'RESTOCK') {
      after += quantity;
      product['stock_qty'] = after.toStringAsFixed(2);
      if (variantId != null && product['variants'] is List) {
        final variants = List<Map<String, dynamic>>.from(
          (product['variants'] as List).whereType<Map>().map(
            (value) => Map<String, dynamic>.from(value),
          ),
        );
        final index = variants.indexWhere(
          (variant) =>
              '${variant['id']}' == variantId ||
              '${variant['client_uuid']}' == variantId,
        );
        if (index >= 0 && variants[index].containsKey('stock_qty')) {
          variants[index]['stock_qty'] =
              (_number(variants[index]['stock_qty']) + quantity)
                  .toStringAsFixed(2);
          product['variants'] = variants;
        }
      }
      await transaction.update(
        'products',
        {'stock_qty': after, 'json': jsonEncode(product)},
        where: 'id = ?',
        whereArgs: [id],
      );
    }
    await _insertStockMovement(
      transaction,
      product: product,
      movementType: disposition == 'RESTOCK'
          ? 'refund_restock'
          : 'refund_damaged',
      qtyChange: disposition == 'RESTOCK' ? quantity : 0,
      qtyBefore: before,
      qtyAfter: after,
      reason: reason,
      performedBy: authorizedBy,
      variantId: variantId,
      sourceId: sourceId,
    );
  }

  Future<int> recordReceiptReprint(String clientSaleId) async {
    return db.transaction((transaction) async {
      final rows = await transaction.query(
        'receipts',
        columns: ['reprint_count'],
        where: 'client_sale_id = ?',
        whereArgs: [clientSaleId],
        limit: 1,
      );
      if (rows.isEmpty) throw StateError('Receipt was not found.');
      final count = (rows.first['reprint_count']! as int) + 1;
      await transaction.update(
        'receipts',
        {
          'reprint_count': count,
          'last_reprinted_at': DateTime.now().toUtc().toIso8601String(),
        },
        where: 'client_sale_id = ?',
        whereArgs: [clientSaleId],
      );
      return count;
    });
  }

  Future<Map<String, dynamic>?> receiptById(String clientSaleId) async {
    final rows = await db.query(
      'receipts',
      where: 'client_sale_id = ?',
      whereArgs: [clientSaleId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final receipt = Map<String, dynamic>.from(
      jsonDecode(rows.first['receipt_json']! as String) as Map,
    );
    receipt['reprint_count'] = rows.first['reprint_count'];
    receipt['last_reprinted_at'] = rows.first['last_reprinted_at'];
    receipt['shift_id'] = rows.first['shift_id'];
    return receipt;
  }

  Future<Map<String, dynamic>> _insertStockMovement(
    Transaction transaction, {
    required Map<String, dynamic> product,
    required String movementType,
    required double qtyChange,
    required double qtyBefore,
    required double qtyAfter,
    double? unitCost,
    String? batchNumber,
    String? expiryDate,
    String? reason,
    Map<String, dynamic>? performedBy,
    String? variantId,
    String? sourceId,
  }) async {
    final movement = <String, dynamic>{
      'uuid': const Uuid().v4(),
      'product_id': product['id'],
      'product_name': product['name'] ?? '',
      'variant_id': variantId,
      'source_id': sourceId,
      'movement_type': movementType,
      'qty_change': qtyChange,
      'qty_before': qtyBefore,
      'qty_after': qtyAfter,
      'unit_cost': unitCost,
      'batch_number': batchNumber,
      'expiry_date': expiryDate,
      'reason': reason,
      'performed_by_user_id': performedBy?['id'],
      'performed_by_name': performedBy?['name'],
      'sync_status': 'pending',
      'created_at': DateTime.now().toUtc().toIso8601String(),
    };
    await transaction.insert('stock_movements', movement);
    return movement;
  }

  static Future<int> _nextId(Transaction transaction, String table) async {
    if (!{'categories', 'products', 'staff'}.contains(table)) {
      throw ArgumentError.value(
        table,
        'table',
        'Unsupported local entity table',
      );
    }
    final rows = await transaction.rawQuery(
      'SELECT COALESCE(MAX(id), 0) + 1 AS next_id FROM $table',
    );
    return rows.first['next_id']! as int;
  }

  static int? _intOrNull(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse('$value');
  }

  static String? _optionalText(dynamic value) {
    final text = value?.toString().trim();
    return text == null || text.isEmpty ? null : text;
  }

  static String _slugify(String value, int id) {
    final slug = value
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    return slug.isEmpty ? 'category-$id' : slug;
  }

  static List<Map<String, dynamic>> _normalizeVariants(dynamic value) {
    if (value is! List) return <Map<String, dynamic>>[];
    var nextId = 0;
    final variants = <Map<String, dynamic>>[];
    for (final rawVariant in value.whereType<Map>()) {
      final variant = Map<String, dynamic>.from(rawVariant);
      final id = _intOrNull(variant['id']);
      final variantId = id ?? ++nextId;
      nextId = max(nextId, variantId);
      final name = '${variant['name'] ?? ''}'.trim();
      if (name.isEmpty) continue;
      final price = _number(variant['selling_price']);
      final rawCost = variant['cost_price'];
      final cost = rawCost == null || '$rawCost'.trim().isEmpty
          ? null
          : _number(rawCost);
      final rawReorder = variant['reorder_level'];
      final reorderLevel = rawReorder == null || '$rawReorder'.trim().isEmpty
          ? null
          : _number(rawReorder);
      if (!price.isFinite ||
          price < 0 ||
          (cost != null && (!cost.isFinite || cost < 0)) ||
          (reorderLevel != null &&
              (!reorderLevel.isFinite || reorderLevel < 0))) {
        throw ArgumentError(
          'Variant price, cost, and reorder values must be non-negative.',
        );
      }
      variants.add({
        ...variant,
        'id': variantId,
        'client_uuid': variant['client_uuid'] ?? const Uuid().v4(),
        'name': name,
        'sku': _optionalText(variant['sku']),
        'barcode': _optionalText(variant['barcode']),
        'selling_price': price,
        'cost_price': cost,
        'cost_price_centavos': cost == null ? null : (cost * 100).round(),
        'reorder_level': reorderLevel,
        'is_active': variant['is_active'] != false,
      });
    }
    return variants;
  }

  static Map<String, dynamic> _newOfflineVerifier(String pin) {
    final random = Random.secure();
    final salt = List<int>.generate(
      16,
      (_) => random.nextInt(256),
    ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
    return {'salt': salt, 'hash': pinVerifier(salt, pin)};
  }

  static bool _isOwnerRole(dynamic role) =>
      role == 'owner' || role == 'tenant_admin';

  static bool _hasOfflineVerifier(dynamic value) =>
      value is Map &&
      value['salt'] is String &&
      RegExp(r'^[0-9a-f]{32}$').hasMatch(value['salt'] as String) &&
      value['hash'] is String &&
      RegExp(r'^[0-9a-f]{64}$').hasMatch(value['hash'] as String);

  static bool _boolValue(dynamic value, {required bool fallback}) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      if (value.toLowerCase() == 'true' || value == '1') return true;
      if (value.toLowerCase() == 'false' || value == '0') return false;
    }
    return fallback;
  }

  Future<void> _adjustInventory(
    Transaction transaction,
    Map<int, double> quantities, {
    required double multiplier,
    bool allowNegativeStock = true,
  }) async {
    for (final entry in quantities.entries) {
      final rows = await transaction.query(
        'products',
        columns: ['json'],
        where: 'id = ?',
        whereArgs: [entry.key],
        limit: 1,
      );
      if (rows.isEmpty) {
        throw StateError('Product ${entry.key} is missing from local catalog.');
      }
      final product = Map<String, dynamic>.from(
        jsonDecode(rows.first['json']! as String) as Map,
      );
      if (product['track_inventory'] != true) continue;
      final current = _number(product['stock_qty']);
      final updatedStock = current + entry.value * multiplier;
      if (!allowNegativeStock && updatedStock < -0.000001) {
        throw StateError('Insufficient stock for ${product['name']}.');
      }
      product['stock_qty'] = updatedStock.toStringAsFixed(2);
      await transaction.update(
        'products',
        {'stock_qty': updatedStock, 'json': jsonEncode(product)},
        where: 'id = ?',
        whereArgs: [entry.key],
      );
    }
  }

  Future<void> _adjustVariantInventory(
    Transaction transaction,
    dynamic saleItems, {
    required double multiplier,
  }) async {
    if (saleItems is! List) return;
    for (final item in saleItems.whereType<Map>()) {
      final productId = _intOrNull(item['product_id']);
      final variantId = item['product_variant_id']?.toString();
      final quantity = _number(item['quantity']);
      if (productId == null ||
          variantId == null ||
          quantity <= 0 ||
          !quantity.isFinite) {
        continue;
      }
      final rows = await transaction.query(
        'products',
        columns: ['json'],
        where: 'id = ?',
        whereArgs: [productId],
        limit: 1,
      );
      if (rows.isEmpty) continue;
      final product = Map<String, dynamic>.from(
        jsonDecode(rows.first['json']! as String) as Map,
      );
      if (product['track_inventory'] != true || product['variants'] is! List) {
        continue;
      }
      final variants = List<Map<String, dynamic>>.from(
        (product['variants'] as List).whereType<Map>().map(
          (value) => Map<String, dynamic>.from(value),
        ),
      );
      final index = variants.indexWhere(
        (variant) =>
            '${variant['id']}' == variantId ||
            '${variant['client_uuid']}' == variantId,
      );
      if (index < 0 || !variants[index].containsKey('stock_qty')) continue;
      final current = _number(variants[index]['stock_qty']);
      final updated = current + quantity * multiplier;
      variants[index]['stock_qty'] = updated.toStringAsFixed(2);
      product['variants'] = variants;
      await transaction.update(
        'products',
        {'json': jsonEncode(product)},
        where: 'id = ?',
        whereArgs: [productId],
      );
    }
  }

  Future<List<Map<String, dynamic>>> receipts() async {
    final rows = await db.query('receipts', orderBy: 'created_at DESC');
    return rows.map((row) {
      final receipt = Map<String, dynamic>.from(
        jsonDecode(row['receipt_json']! as String) as Map,
      );
      receipt['reprint_count'] = row['reprint_count'];
      receipt['last_reprinted_at'] = row['last_reprinted_at'];
      receipt['shift_id'] = row['shift_id'];
      return receipt;
    }).toList();
  }
}

class ReceiptNumbers {
  const ReceiptNumbers({
    required this.receiptNumber,
    required this.dailyOrderNumber,
  });

  final String receiptNumber;
  final int dailyOrderNumber;
}
