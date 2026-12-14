import 'dart:convert';
import 'dart:io';

import 'package:ca_pos_mobile/core/licensing/offline_license_verifier.dart';
import 'package:ca_pos_mobile/core/licensing/store_entitlements.dart';
import 'package:ca_pos_mobile/core/persistence/pos_database.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test(
    'v14 migration generates immutable store_uuid and keeps catalog',
    () async {
      final directory = await Directory.systemTemp.createTemp('ca_pos_v14_');
      addTearDown(() => directory.delete(recursive: true));
      final databasePath = path.join(directory.path, 'legacy.db');
      final legacy = await databaseFactory.openDatabase(
        databasePath,
        options: OpenDatabaseOptions(
          version: 14,
          onCreate: (db, _) async {
            await db.execute(
              'CREATE TABLE products (id INTEGER PRIMARY KEY, name TEXT NOT NULL, json TEXT NOT NULL)',
            );
            await db.execute(
              'CREATE TABLE store_settings (id INTEGER PRIMARY KEY, json TEXT NOT NULL)',
            );
            await db.insert('store_settings', {'id': 1, 'json': '{}'});
            for (var index = 1; index <= 17; index++) {
              await db.insert('products', {
                'id': index,
                'name': 'Legacy $index',
                'json': jsonEncode({
                  'id': index,
                  'name': 'Legacy $index',
                  'is_active': true,
                }),
              });
            }
          },
        ),
      );
      await legacy.close();

      final database = await PosDatabase.open(databasePath: databasePath);
      addTearDown(database.close);
      expect(await database.db.getVersion(), 17);
      final identity = await database.licenseIdentity();
      final storeUuid = '${identity['store_uuid']}';
      expect(storeUuid, matches(RegExp(r'^[0-9a-f-]{36}$')));
      expect(await database.db.query('products'), hasLength(17));
      await expectLater(
        database.db.update('app_store_identity', {
          'store_uuid': '00000000-0000-4000-8000-000000000001',
        }, where: 'id = 1'),
        throwsA(isA<DatabaseException>()),
      );
    },
  );

  test(
    'Ed25519 verifier validates lifetime, mismatch, tampering and expiry',
    () async {
      final algorithm = Ed25519();
      final keyPair = await algorithm.newKeyPair();
      final publicKey = await keyPair.extractPublicKey();
      final verifier = OfflineLicenseVerifier(publicKeyBytes: publicKey.bytes);
      final storeUuid = '11111111-1111-4111-8111-111111111111';
      final lifetime = await _signToken(
        algorithm,
        keyPair,
        storeUuid,
        'PRO',
        null,
      );
      final valid = await verifier.verify(
        token: lifetime,
        localStoreUuid: storeUuid,
        nowUtc: DateTime.utc(2026, 1, 1),
      );
      expect(valid.isPro, isTrue);
      expect(valid.status, LicenseStatus.pro);

      final mismatch = await _signToken(
        algorithm,
        keyPair,
        '22222222-2222-4222-8222-222222222222',
        'PRO',
        null,
      );
      final mismatchResult = await verifier.verify(
        token: mismatch,
        localStoreUuid: storeUuid,
        nowUtc: DateTime.utc(2026, 1, 1),
      );
      expect(mismatchResult.status, LicenseStatus.storeUuidMismatch);

      final tamperIndex = lifetime.length - 4;
      final replacementChar = lifetime[tamperIndex] == 'A' ? 'B' : 'A';
      final altered =
          '${lifetime.substring(0, tamperIndex)}$replacementChar${lifetime.substring(tamperIndex + 1)}';
      final alteredResult = await verifier.verify(
        token: altered,
        localStoreUuid: storeUuid,
        nowUtc: DateTime.utc(2026, 1, 1),
      );
      expect(
        alteredResult.status,
        anyOf(LicenseStatus.invalidSignature, LicenseStatus.malformed),
      );

      final expiring = await _signToken(
        algorithm,
        keyPair,
        storeUuid,
        'PRO',
        '2026-06-01T00:00:00Z',
      );
      final before = await verifier.verify(
        token: expiring,
        localStoreUuid: storeUuid,
        nowUtc: DateTime.utc(2026, 5, 1),
      );
      expect(before.isPro, isTrue);
      final after = await verifier.verify(
        token: expiring,
        localStoreUuid: storeUuid,
        nowUtc: DateTime.utc(2026, 7, 1),
      );
      expect(after.status, LicenseStatus.expired);

      final clock = await verifier.verify(
        token: expiring,
        localStoreUuid: storeUuid,
        nowUtc: DateTime.utc(2026, 5, 1),
        lastSeenUtc: DateTime.utc(2026, 5, 10),
      );
      expect(clock.status, LicenseStatus.clockTampered);
    },
  );

  test('Free SKU cap, Pro activation, downgrade keep existing data', () async {
    final directory = await Directory.systemTemp.createTemp('ca_pos_license_');
    addTearDown(() => directory.delete(recursive: true));
    final algorithm = Ed25519();
    final keyPair = await algorithm.newKeyPair();
    final publicKey = await keyPair.extractPublicKey();
    final database = await PosDatabase.open(
      databasePath: path.join(directory.path, 'store.db'),
      licensePublicKeyBytes: publicKey.bytes,
    );
    addTearDown(database.close);
    await database.saveLocalStoreProfile({
      'store_uuid': await database.storeUuid(),
      'store_name': 'Standalone License Test',
    });

    for (var index = 1; index <= 15; index++) {
      await database.saveProduct({
        'name': 'Product $index',
        'selling_price': 10,
        'stock_qty': 1,
      });
    }
    await expectLater(
      database.saveProduct({
        'name': 'Blocked 16',
        'selling_price': 10,
        'stock_qty': 1,
      }),
      throwsA(isA<ProTierRequiredException>()),
    );

    final storeUuid = await database.storeUuid();
    final token = await _signToken(algorithm, keyPair, storeUuid, 'PRO', null);
    final activated = await database.activateLicense(
      token,
      publicKeyBytes: publicKey.bytes,
      nowUtc: DateTime.utc(2026, 1, 1),
    );
    expect(activated.isPro, isTrue);
    expect((await database.currentEntitlements()).isPro, isTrue);
    await database.saveProduct({
      'name': 'Pro 16',
      'selling_price': 10,
      'stock_qty': 1,
    });
    await database.saveProduct({
      'name': 'Pro 17',
      'selling_price': 10,
      'stock_qty': 1,
    });
    expect(await database.db.query('products'), hasLength(17));
    await database.savePosPreferences(themeSeedKey: 'OCEAN');

    await database.removeLicense();
    expect((await database.currentEntitlements()).isFree, isTrue);
    expect(await database.db.query('products'), hasLength(17));
    await database.savePosPreferences(themeSeedKey: 'AMBER');
    expect((await database.storeSettings())?['theme_seed_key'], 'AMBER');
    await expectLater(
      database.saveProduct({
        'name': 'Blocked 18',
        'selling_price': 10,
        'stock_qty': 1,
      }),
      throwsA(isA<ProTierRequiredException>()),
    );
  });
}

Future<String> _signToken(
  Ed25519 algorithm,
  SimpleKeyPair keyPair,
  String storeUuid,
  String tier,
  String? expiresAt,
) async {
  final payload = base64UrlEncode(
    utf8.encode(
      jsonEncode({
        'v': 1,
        'store_uuid': storeUuid,
        'tier': tier,
        'licensee': 'Test Store',
        'issued_at': '2026-01-01T00:00:00Z',
        'expires_at': expiresAt,
      }),
    ),
  ).replaceAll('=', '');
  final signed = await algorithm.sign(
    utf8.encode('CAPOS1.$payload'),
    keyPair: keyPair,
  );
  final signature = base64UrlEncode(signed.bytes).replaceAll('=', '');
  return 'CAPOS1.$payload.$signature';
}
