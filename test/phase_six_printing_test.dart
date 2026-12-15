import 'dart:convert';
import 'dart:io';

import 'package:ca_pos_mobile/core/persistence/pos_database.dart';
import 'package:ca_pos_mobile/core/printing/escpos_receipt_builder.dart';
import 'package:ca_pos_mobile/core/printing/pos_printer_transport.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Ed25519 testAlgorithm;
  late SimpleKeyPair testKeyPair;
  late SimplePublicKey testPublicKey;
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    testAlgorithm = Ed25519();
    testKeyPair = await testAlgorithm.newKeyPair();
    testPublicKey = await testKeyPair.extractPublicKey();
  });

  test('v13 migration adds printer settings with safe defaults', () async {
    final directory = await Directory.systemTemp.createTemp('ca_pos_v13_');
    addTearDown(() => directory.delete(recursive: true));
    final databasePath = path.join(directory.path, 'legacy.db');
    final legacy = await databaseFactory.openDatabase(
      databasePath,
      options: OpenDatabaseOptions(
        version: 13,
        onCreate: (db, _) async {
          await db.execute(
            'CREATE TABLE store_settings (id INTEGER PRIMARY KEY, json TEXT NOT NULL)',
          );
          await db.insert('store_settings', {'id': 1, 'json': '{"kept":true}'});
        },
      ),
    );
    await legacy.close();

    final database = await PosDatabase.open(databasePath: databasePath);
    addTearDown(database.close);
    expect(await database.db.getVersion(), 17);
    final settings = (await database.db.query('store_settings')).single;
    expect(settings['json'], '{"kept":true}');
    expect(settings['printer_enabled'], 0);
    expect(settings['printer_transport'], 'NONE');
    expect(settings['printer_target'], isNull);
    expect(settings['printer_paper_mm'], 58);
    expect(settings['open_drawer_on_cash'], 0);
    expect(settings['drawer_kick_pin'], 2);
    expect(settings['receipt_footer_text'], 'Thank you for your purchase!');
  });

  test(
    'ESC/POS receipts stay within width and emit cash drawer pulses safely',
    () {
      final sale = <String, dynamic>{
        'client_sale_id': 'sale-1',
        'shift_uuid': 'shift-1',
        'status': 'completed',
        'order_type': 'delivery',
        'table_label': 'Should not print for delivery',
        'sold_at': '2025-01-01T10:00:00Z',
        'cashier_name': 'Cashier',
        'subtotal': 251,
        'grand_total': 241,
        'sc_pwd_discount_centavos': 1000,
        'sc_pwd_id': 'PWD-001',
        'sc_pwd_name': 'Customer Name',
        'sale_items': [
          {
            'quantity': 2,
            'unit_price': 125.5,
            'line_total': 251,
            'product_name': 'A very long product description that wraps cleanly at either paper width',
            'line_discount_centavos': 250,
            'allocated_cart_discount_centavos': 500,
          },
        ],
        'payments': [
          {
            'method': 'cash',
            'applied_centavos': 15000,
            'tendered_centavos': 20000,
            'change_centavos': 5000,
          },
          {'method': 'gcash', 'applied_centavos': 9100},
        ],
      };
      final receipt = <String, dynamic>{
        'sale': sale,
        'tax_regime': 'VAT_REGISTERED',
        'taxableSalesCentavos': 21400,
        'vatAmountCentavos': 2400,
        'vatExemptSalesCentavos': 2700,
        'receipt_loyalty_points': {
          'customer_name': 'Member',
          'points_earned': 3,
          'points_redeemed': 1,
          'points_balance': 12,
        },
      };
      final receiptSettings = {
        'store_name': 'Tindahan',
        'receipt_address': 'Manila',
        'tin': '123-456',
        'receipt_footer_text': 'Salamat!',
      };
      for (final paperWidth in [58, 80]) {
        final builder = EscPosReceiptBuilder(paperWidthMm: paperWidth);
        final lines = builder.saleReceiptLines(
          receipt: receipt,
          receiptSettings: receiptSettings,
        );
        expect(lines.every((line) => line.length <= builder.columns), isTrue);
        expect(lines.join('\n'), contains('SC/PWD ID'));
        expect(lines.join('\n'), contains('VATable Sales'));
        expect(lines.join('\n'), contains('GCASH'));
        expect(lines.join('\n'), contains('Order Type'));
        expect(lines.join('\n'), contains('Delivery'));
        expect(lines.where((line) => line.startsWith('Table')).isEmpty, isTrue);
        expect(lines.join('\n'), contains('LOYALTY POINTS'));

        final bytes = builder.buildSaleReceiptBytes(
          receipt: receipt,
          receiptSettings: receiptSettings,
          storeSettings: const {},
          openDrawerOnCash: true,
          drawerKickPin: 5,
        );
        expect(lines.join('\n'), isNot(contains('₱')));
        expect(_containsSequence(bytes, utf8.encode('₱')), isFalse);
        expect(bytes.sublist(bytes.length - 5), [0x1B, 0x70, 0x01, 0x19, 0xFA]);

        final noDrawer = builder.buildSaleReceiptBytes(
          receipt: {
            'sale': {
              ...sale,
              'payments': [
                {'method': 'gcash', 'applied_centavos': 24100},
              ],
            },
          },
          receiptSettings: receiptSettings,
          storeSettings: const {},
          openDrawerOnCash: true,
        );
        expect(
          _containsSequence(noDrawer, EscPosReceiptBuilder.drawerKickBytes(2)),
          isFalse,
        );
        final manualReprint = builder.buildSaleReceiptBytes(
          receipt: receipt,
          receiptSettings: receiptSettings,
          storeSettings: const {},
          openDrawerOnCash: true,
          allowDrawerKick: false,
        );
        expect(
          _containsSequence(
            manualReprint,
            EscPosReceiptBuilder.drawerKickBytes(2),
          ),
          isFalse,
        );
      }

      final shiftBytes = EscPosReceiptBuilder(paperWidthMm: 58)
          .buildShiftReportBytes({
            'shift_uuid': 'shift-1',
            'openingFloatCentavos': 10000,
            'cashSalesInCentavos': 20000,
            'voidCashOutCentavos': 1000,
            'refundCashOutCentavos': 2000,
            'pettyCashInCentavos': 3000,
            'pettyCashOutCentavos': 4000,
            'expectedCashCentavos': 26000,
            'countedCashCentavos': 25000,
            'varianceCents': -1000,
            'netSalesCentavos': 30000,
            'gcashCentavos': 5000,
          }, isClosed: true);
      final shiftText = ascii.decode(shiftBytes);
      for (final label in [
        'Opening Float',
        'Cash Sales In',
        'Void Cash Out',
        'Refund Cash Out',
        'Petty Cash In',
        'Petty Cash Out',
        'Expected Drawer Cash',
        'Variance',
        'Net Sales',
        'GCash',
      ]) {
        expect(shiftText, contains(label));
      }
    },
  );

  test(
    'ESC/POS receipts render configured VAT rates and Non-VAT correctly',
    () {
      final builder = EscPosReceiptBuilder(paperWidthMm: 58);
      final receipt = <String, dynamic>{
        'sale': <String, dynamic>{
          'status': 'completed',
          'gross_centavos': 10000,
          'net_centavos': 10000,
          'vat_amount_centavos': 1200,
        },
        'tax_regime': 'VAT_REGISTERED',
        'taxableSalesCentavos': 10000,
        'vatExemptSalesCentavos': 0,
      };

      for (final testCase in [
        (rate: 12.0, label: '12% VAT'),
        (rate: 8.5, label: '8.5% VAT'),
        (rate: 10.0, label: '10% VAT'),
      ]) {
        final lines = builder.saleReceiptLines(
          receipt: receipt,
          receiptSettings: const {},
          storeSettings: {
            'tax_regime': 'VAT_REGISTERED',
            'vat_registered': true,
            'vat_rate': testCase.rate,
          },
        );
        final text = lines.join('\n');
        expect(text, contains(testCase.label));
        expect(text, contains('VATable Sales'));
      }

      for (final storeSettings in [
        {
          'tax_regime': 'VAT_REGISTERED',
          'vat_registered': true,
          'vat_rate': 0.0,
        },
        {'tax_regime': 'NON_VAT', 'vat_registered': false, 'vat_rate': 12.0},
      ]) {
        final lines = builder.saleReceiptLines(
          receipt: receipt,
          receiptSettings: const {},
          storeSettings: storeSettings,
        );
        final text = lines.join('\n');
        expect(text, contains('NON-VAT'));
        expect(text, isNot(contains('VATable Sales')));
        expect(text, isNot(contains(RegExp(r'\d+(?:\.\d+)?% VAT'))));
      }
    },
  );

  test(
    'printer settings persist and print failure leaves queued sale intact',
    () async {
      final directory = await Directory.systemTemp.createTemp('ca_pos_print_');
      addTearDown(() => directory.delete(recursive: true));
      final databasePath = path.join(directory.path, 'store.db');
      var database = await PosDatabase.open(
        databasePath: databasePath,
        licensePublicKeyBytes: testPublicKey.bytes,
      );
      await _activateTestPro(database, testAlgorithm, testKeyPair);
      await database.savePrinterSettings(
        enabled: true,
        transport: 'WINDOWS_SPOOLER',
        target: 'Thermal Printer',
        paperWidthMm: 80,
        openDrawerOnCash: true,
        drawerKickPin: 5,
        footerText: 'Thank you!',
      );
      await database.setSingleton('current_shift', {
        'uuid': 'print-shift',
        'status': 'open',
        'opening_cash': 100,
        'cashier_id': 1,
        'cashier_role': 'owner',
      });
      await database.enqueueSale(
        clientSaleId: 'committed-sale',
        shiftId: 'print-shift',
        sale: {
          'shift_id': 'print-shift',
          'status': 'completed',
          'grand_total': 1.0,
          'sale_items': const [],
          'payments': [
            {
              'method': 'CASH',
              'amount': 1.0,
              'applied_centavos': 100,
              'tendered_centavos': 100,
              'change_centavos': 0,
            },
          ],
        },
      );
      final receipt = (await database.receiptById('committed-sale'))!;
      final savedPrinterSettings = (await database.storeSettings())!;
      expect(savedPrinterSettings['printer_paper_mm'], 80);
      expect(savedPrinterSettings['drawer_kick_pin'], 5);
      expect(savedPrinterSettings['receipt_footer_text'], 'Thank you!');
      await database.close();

      database = await PosDatabase.open(
        databasePath: databasePath,
        licensePublicKeyBytes: testPublicKey.bytes,
      );
      addTearDown(database.close);
      expect((await database.storeSettings())!['printer_paper_mm'], 80);
      expect((await database.storeSettings())!['drawer_kick_pin'], 5);

      final transport = FakePrinterTransport()
        ..failure = StateError('printer is out of paper');
      final controller = PosPrintController(transport);
      await expectLater(
        controller.printSaleReceipt(
          receipt: receipt,
          receiptSettings: const {'store_name': 'CA POS'},
          storeSettings: await database.storeSettings() ?? const {},
          printerSettings: savedPrinterSettings,
          allowDrawerKick: true,
        ),
        throwsA(isA<StateError>()),
      );
      expect(await database.pendingCount(), 1);
      expect(
        (await database.db.query(
          'drawer_movements',
          where: 'shift_id = ?',
          whereArgs: ['print-shift'],
        )),
        hasLength(2),
      );
    },
  );
}

Future<void> _activateTestPro(
  PosDatabase database,
  Ed25519 algorithm,
  SimpleKeyPair keyPair,
) async {
  final storeUuid = await database.storeUuid();
  await database.saveLocalStoreProfile({
    'store_uuid': storeUuid,
    'store_name': 'Phase 6 test',
  });
  final payload = base64UrlEncode(
    utf8.encode(
      jsonEncode({
        'v': 1,
        'store_uuid': storeUuid,
        'tier': 'PRO',
        'licensee': 'Phase 6 test',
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

bool _containsSequence(List<int> source, List<int> sequence) {
  for (var start = 0; start <= source.length - sequence.length; start++) {
    var matches = true;
    for (var index = 0; index < sequence.length; index++) {
      if (source[start + index] != sequence[index]) {
        matches = false;
        break;
      }
    }
    if (matches) return true;
  }
  return false;
}
