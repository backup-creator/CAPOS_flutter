import 'package:ca_pos_mobile/core/models/offline_sale.dart';
import 'package:ca_pos_mobile/core/network/mobile_api.dart';
import 'package:ca_pos_mobile/core/security/offline_pin.dart';
import 'package:ca_pos_mobile/core/utils/sale_math.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:ca_pos_mobile/core/persistence/pos_database.dart';

void main() {
  group('admin bridge URL handling', () {
    test(
      'rewrites loopback host while preserving the bridge path and token',
      () {
        final url = MobileApi.resolveAdminBridgeUrl(
          'http://127.0.0.1:8000/mobile-bridge/login?token=one-time',
          Uri.parse('http://192.168.1.101:8000'),
        );

        expect(
          url.toString(),
          'http://192.168.1.101:8000/mobile-bridge/login?token=one-time',
        );
      },
    );

    test('rejects unsupported server hosts and admin targets', () {
      expect(
        () => MobileApi.resolveAdminBridgeUrl(
          'https://other.example/mobile-bridge/login?token=secret',
          Uri.parse('http://192.168.1.101:8000'),
        ),
        throwsFormatException,
      );
      expect(MobileApi.adminTargets, contains('/settings'));
      expect(MobileApi.adminTargets, isNot(contains('/pos')));
    });

    test('does not rewrite loopback URLs for public server origins', () {
      expect(
        () => MobileApi.resolveAdminBridgeUrl(
          'http://127.0.0.1:8000/mobile-bridge/login?token=one-time',
          Uri.parse('https://store.example.test'),
        ),
        throwsFormatException,
      );
    });
  });

  group('offline PIN verifier', () {
    test('hashes ASCII salt, colon, and PIN as UTF-8 SHA-256 hex', () {
      const salt = '0123456789abcdef0123456789abcdef';
      const expected =
          'f2cf210a9bf13ca5830ad8a3b2a6790fff9870ab6454e2885e8a02d2cdb34b3d';
      expect(pinVerifier(salt, '1234'), expected);
      expect(
        verifyOfflinePin(pin: '1234', salt: salt, expectedHash: expected),
        isTrue,
      );
      expect(
        verifyOfflinePin(pin: '1235', salt: salt, expectedHash: expected),
        isFalse,
      );
    });

    test('rejects invalid PIN and verifier formats', () {
      expect(
        verifyOfflinePin(
          pin: '12 34',
          salt: '0123456789abcdef0123456789abcdef',
          expectedHash: '0' * 64,
        ),
        isFalse,
      );
      expect(
        verifyOfflinePin(
          pin: '1234',
          salt: 'not-a-salt',
          expectedHash: '0' * 64,
        ),
        isFalse,
      );
    });
  });

  group('POS arithmetic', () {
    test('rounds each cart line and totals fractional weights', () {
      final lines = [
        const CartLine(unitPrice: 12.5, quantity: .25),
        const CartLine(unitPrice: 20, quantity: .5),
      ];
      expect(lines.first.total, 3.13);
      expect(subtotalOf(lines), 13.13);
    });

    test('uses the contract Senior/PWD discount and computes VAT included', () {
      expect(seniorPwdDiscount(100.03), 20.01);
      expect(vatInclusiveComponent(112), closeTo(12, 0.000001));
      expect(grandTotal(subtotal: 100.03, discount: 20.01), 80.02);
    });
  });

  test('offline sale JSON round-trip preserves contract fields and decimal quantity', () {
    final sale = OfflineSale('local-sale-01', {
      'shift_uuid': '8f69ac51-bf23-4f90-b2d8-d0a8f48c2890',
      'offline_queued': true,
      'sale_items': [
        {'product_id': 9, 'quantity': .25, 'unit_name': 'kg'},
      ],
      'payments': [
        {'uuid': 'payment-uuid', 'method': 'cash', 'amount': 3.13},
      ],
    });

    final restored = OfflineSale.decode(sale.clientSaleId, sale.encode());

    expect(restored.clientSaleId, 'local-sale-01');
    expect(restored.payload['offline_queued'], isTrue);
    expect((restored.payload['sale_items'] as List).single['quantity'], .25);
    expect((restored.payload['payments'] as List).single['method'], 'cash');
  });

  test(
    'SQLite hydrates contract tables and returns pending sales for sync',
    () async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final database = await PosDatabase.open(
        databasePath: inMemoryDatabasePath,
      );
      addTearDown(database.db.close);

      await database.hydrate(
        {
          'tenant': {'id': 7, 'store_archetype': 'weight_bulk'},
          'entitlements': {
            'enabled_modules': ['weight_bulk'],
          },
          'receipt_settings': {'receipt_paper_width': '58mm'},
          'store_settings': {
            'allow_negative_stock': true,
            'require_pin_for_line_void': false,
            'vat_registered': true,
            'vat_rate': 12,
          },
          'categories': [
            {'id': 2, 'name': 'Produce', 'slug': 'produce', 'sort_order': 0},
          ],
          'products': [
            {
              'id': 81,
              'category_id': 2,
              'name': 'Rice',
              'sku': 'RICE',
              'stock_qty': '5.00',
              'selling_price': '10.00',
              'active_batches': [
                {
                  'batch_number': 'B-1',
                  'expiry_date': '2027-01-31',
                  'qty_change': '5.00',
                  'qty_after': '5.00',
                },
              ],
            },
          ],
          'staff': [
            {
              'id': 25,
              'name': 'Cashier',
              'role': 'tenant_user',
              'offline_verifier': null,
            },
          ],
          'loyalty_program': null,
          'loyalty_customers': [],
          'business_day': {'id': 3, 'status': 'open'},
          'current_shift': {
            'uuid': '8f69ac51-bf23-4f90-b2d8-d0a8f48c2890',
            'status': 'open',
          },
        },
        localProfile: {
          'store_uuid': 'local-store-01',
          'store_name': 'Local Store',
          'owner_name': 'Owner',
          'mode': 'standalone',
        },
      );

      final tables = await database.db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table'",
      );
      final tableNames = tables.map((row) => row['name']).toSet();
      for (final table in [
        'tenant',
        'entitlements',
        'receipt_settings',
        'local_profile',
        'categories',
        'products',
        'product_batches',
        'staff',
        'loyalty_program',
        'loyalty_customers',
        'business_day',
        'current_shift',
        'offline_sales_queue',
      ]) {
        expect(tableNames, contains(table), reason: '$table should be created');
      }
      expect(await database.db.query('product_batches'), hasLength(1));
      expect(await database.db.query('loyalty_customers'), isEmpty);
      expect(await database.storeSettings(), {
        'allow_negative_stock': true,
        'require_pin_for_line_void': false,
        'vat_registered': true,
        'vat_rate': 12,
        'tax_regime': 'VAT_REGISTERED',
        'manual_discount_pin_threshold': 0.0,
        'pos_view_mode': 'TOUCH_TILE',
        'theme_seed_key': 'EMERALD',
        'show_product_images': true,
        'printer_enabled': false,
        'printer_transport': 'NONE',
        'printer_target': null,
        'printer_paper_mm': 58,
        'open_drawer_on_cash': false,
        'drawer_kick_pin': 2,
        'receipt_footer_text': 'Thank you for your purchase!',
        'store_logo_blob': null,
        'gcash_qr_blob': null,
        'maya_qr_blob': null,
      });
      expect(
        (await database.localStoreProfile())?['store_uuid'],
        'local-store-01',
      );
      final localProductId = await database.addLocalProduct(
        name: 'Local product',
        sellingPrice: 12.5,
        openingStock: 4,
      );
      expect(localProductId, 82);
      expect(
        (await database.productById(localProductId))?['selling_price'],
        12.5,
      );
      for (var attempt = 0; attempt < 5; attempt++) {
        await database.recordLocalPinFailure();
      }
      expect(await database.localPinLockRemaining(), isNotNull);
      await database.clearLocalPinFailures();
      expect(await database.localPinLockRemaining(), isNull);

      final sale = {
        'client_sale_id': 'local-sale-01',
        'shift_uuid': '8f69ac51-bf23-4f90-b2d8-d0a8f48c2890',
        'sale_items': [
          {'product_id': 81, 'quantity': .25, 'unit_name': 'kg'},
        ],
      };
      await database.enqueueSale(
        clientSaleId: 'local-sale-01',
        shiftId: '8f69ac51-bf23-4f90-b2d8-d0a8f48c2890',
        sale: sale,
      );
      final pending = await database.pendingSales();

      expect(pending.single['client_sale_id'], 'local-sale-01');
      expect((pending.single['sale_items'] as List).single['quantity'], .25);
      expect(await database.pendingCount(), 1);
    },
  );
}
