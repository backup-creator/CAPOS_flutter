import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:ca_pos_mobile/core/media/pos_image_codec.dart';
import 'package:ca_pos_mobile/core/persistence/pos_database.dart';
import 'package:ca_pos_mobile/theme/app_theme.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as path;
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
    'v12 database preserves branding and preferences through v14 migration',
    () async {
      final directory = await Directory.systemTemp.createTemp('ca_pos_v12_');
      addTearDown(() => directory.delete(recursive: true));
      final filePath = path.join(directory.path, 'legacy.db');
      final legacy = await databaseFactory.openDatabase(
        filePath,
        options: OpenDatabaseOptions(
          version: 12,
          onCreate: (database, version) async {
            await database.execute('''
            CREATE TABLE products (
              id INTEGER PRIMARY KEY,
              name TEXT NOT NULL,
              json TEXT NOT NULL
            )
          ''');
            await database.execute('''
            CREATE TABLE store_settings (
              id INTEGER PRIMARY KEY,
              allow_negative_stock INTEGER,
              require_pin_for_line_void INTEGER,
              vat_registered INTEGER,
              vat_rate REAL,
              tax_regime TEXT,
              json TEXT NOT NULL
            )
          ''');
            await database.insert('products', {
              'id': 7,
              'name': 'Legacy item',
              'json': '{"id":7,"name":"Legacy item"}',
            });
            await database.insert('store_settings', {
              'id': 1,
              'allow_negative_stock': 0,
              'json': '{"allow_negative_stock":false}',
            });
          },
        ),
      );
      await legacy.close();

      final database = await PosDatabase.open(databasePath: filePath);
      addTearDown(database.close);
      expect(await database.db.getVersion(), 17);
      final productColumns = await database.db.rawQuery(
        'PRAGMA table_info(products)',
      );
      final settingsColumns = await database.db.rawQuery(
        'PRAGMA table_info(store_settings)',
      );
      expect(
        productColumns.map((column) => column['name']),
        contains('image_blob'),
      );
      expect(
        settingsColumns.map((column) => column['name']),
        containsAll([
          'store_logo_blob',
          'gcash_qr_blob',
          'maya_qr_blob',
          'pos_view_mode',
          'theme_seed_key',
          'show_product_images',
        ]),
      );
      final migratedSettings = await database.db.query(
        'store_settings',
        where: 'id = 1',
      );
      expect(migratedSettings.single['pos_view_mode'], 'TOUCH_TILE');
      expect(migratedSettings.single['theme_seed_key'], 'EMERALD');
      expect(migratedSettings.single['show_product_images'], 1);
      expect((await database.storeSettings())?['allow_negative_stock'], false);
      expect((await database.productById(7))?['name'], 'Legacy item');
    },
  );

  test(
    'normalized branding and product images persist through database backup',
    () async {
      final directory = await Directory.systemTemp.createTemp('ca_pos_v13_');
      addTearDown(() => directory.delete(recursive: true));
      final database = await PosDatabase.open(
        databasePath: path.join(directory.path, 'store.db'),
        licensePublicKeyBytes: testPublicKey.bytes,
      );
      addTearDown(database.close);
      await _activateTestPro(database, testAlgorithm, testKeyPair);

      final source = _noisyPng(512, 512);
      final thumbnail = PosImageCodec.normalize(
        source,
        PosImageKind.productThumbnail,
      );
      final logo = PosImageCodec.normalize(source, PosImageKind.branding);
      expect(
        thumbnail.length,
        lessThanOrEqualTo(PosImageCodec.productMaxBytes),
      );
      expect(logo.length, lessThanOrEqualTo(PosImageCodec.brandingMaxBytes));
      expect(img.decodeImage(thumbnail)!.width, lessThanOrEqualTo(128));
      expect(img.decodeImage(logo)!.width, lessThanOrEqualTo(256));

      final productId = await database.addLocalProduct(
        name: 'Portable item',
        sellingPrice: 25,
        openingStock: 4,
      );
      await database.saveProductImage(productId: productId, bytes: source);
      await database.saveBrandingImage(imageKey: 'store_logo', bytes: source);
      await database.saveBrandingImage(imageKey: 'gcash_qr', bytes: source);
      await database.saveBrandingImage(imageKey: 'maya_qr', bytes: source);
      final receiptsBeforeQrDisplay = await database.db.rawQuery(
        'SELECT COUNT(*) AS count FROM receipts',
      );
      final queuedSalesBeforeQrDisplay = await database.db.rawQuery(
        'SELECT COUNT(*) AS count FROM offline_sales_queue',
      );
      final drawerBeforeQrDisplay = await database.db.rawQuery(
        'SELECT COUNT(*) AS count FROM drawer_movements',
      );
      expect(receiptsBeforeQrDisplay.single['count'], 0);
      expect(queuedSalesBeforeQrDisplay.single['count'], 0);
      expect(drawerBeforeQrDisplay.single['count'], 0);
      await database.savePosPreferences(
        viewMode: 'SCAN_FIRST',
        themeSeedKey: 'SLATE',
        showProductImages: false,
      );
      await database.hydrate({
        'store_settings': {
          'allow_negative_stock': true,
          'require_pin_for_line_void': false,
          'vat_registered': false,
          'vat_rate': 12,
        },
        'products': [
          {
            'id': productId,
            'category_id': 1,
            'name': 'Portable item',
            'selling_price': 25,
            'stock_qty': 4,
            'track_inventory': true,
          },
        ],
        'categories': const [],
        'staff': const [],
        'loyalty_customers': const [],
      });
      final savedProduct = await database.productById(productId);
      final savedSettings = await database.storeSettings();
      expect(savedProduct?['image_blob'], isA<Uint8List>());
      expect(
        (savedProduct?['image_blob'] as Uint8List).length,
        lessThanOrEqualTo(32768),
      );
      expect(savedSettings?['pos_view_mode'], 'SCAN_FIRST');
      expect(savedSettings?['theme_seed_key'], 'SLATE');
      expect(savedSettings?['show_product_images'], false);
      expect(
        (savedSettings?['store_logo_blob'] as Uint8List).length,
        lessThanOrEqualTo(PosImageCodec.brandingMaxBytes),
      );

      final backup = await database.exportBackup(
        destinationPath: path.join(directory.path, 'restored.db'),
      );
      final restored = await PosDatabase.open(databasePath: backup.path);
      addTearDown(restored.close);
      final restoredProduct = await restored.productById(productId);
      final restoredSettings = await restored.storeSettings();
      expect(restoredProduct?['image_blob'], savedProduct?['image_blob']);
      expect(
        restoredSettings?['store_logo_blob'],
        savedSettings?['store_logo_blob'],
      );
      expect(
        restoredSettings?['gcash_qr_blob'],
        savedSettings?['gcash_qr_blob'],
      );
      expect(restoredSettings?['maya_qr_blob'], savedSettings?['maya_qr_blob']);
      expect(restoredSettings?['pos_view_mode'], 'SCAN_FIRST');
    },
  );

  test('semantic status colors do not vary with curated theme seeds', () {
    for (final seed in AppTheme.seedColors.keys) {
      final semantics = AppTheme.lightFor(seed).extension<PosSemanticColors>()!;
      expect(semantics.positive, PosSemanticColors.locked.positive);
      expect(semantics.warning, PosSemanticColors.locked.warning);
      expect(semantics.danger, PosSemanticColors.locked.danger);
    }
  });
}

Future<void> _activateTestPro(
  PosDatabase database,
  Ed25519 algorithm,
  SimpleKeyPair keyPair,
) async {
  final storeUuid = await database.storeUuid();
  await database.saveLocalStoreProfile({
    'store_uuid': storeUuid,
    'store_name': 'Phase 5 test',
  });
  final payload = base64UrlEncode(
    utf8.encode(
      jsonEncode({
        'v': 1,
        'store_uuid': storeUuid,
        'tier': 'PRO',
        'licensee': 'Phase 5 test',
        'issued_at': DateTime.now().toUtc().toIso8601String(),
        'expires_at': null,
      }),
    ),
  ).replaceAll('=', '');
  final signature = await algorithm.sign(
    utf8.encode('CAPOS1.$payload'),
    keyPair: keyPair,
  );
  await database.activateLicense(
    'CAPOS1.$payload.${base64UrlEncode(signature.bytes).replaceAll('=', '')}',
  );
}

Uint8List _noisyPng(int width, int height) {
  final random = Random(21);
  final image = img.Image(width: width, height: height);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      image.setPixelRgb(
        x,
        y,
        random.nextInt(256),
        random.nextInt(256),
        random.nextInt(256),
      );
    }
  }
  return Uint8List.fromList(img.encodePng(image));
}
