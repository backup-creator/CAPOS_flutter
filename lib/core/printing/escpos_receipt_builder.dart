import 'dart:convert';
import 'dart:math' as math;

class EscPosReceiptBuilder {
  EscPosReceiptBuilder({required this.paperWidthMm})
    : columns = switch (paperWidthMm) {
        58 => 32,
        80 => 48,
        _ => throw ArgumentError.value(paperWidthMm, 'paperWidthMm'),
      };

  final int paperWidthMm;
  final int columns;

  static const initialize = [0x1B, 0x40];
  static const alignLeft = [0x1B, 0x61, 0x00];
  static const alignCenter = [0x1B, 0x61, 0x01];
  static const alignRight = [0x1B, 0x61, 0x02];
  static const boldOn = [0x1B, 0x45, 0x01];
  static const boldOff = [0x1B, 0x45, 0x00];
  static const feedAndCut = [0x1D, 0x56, 0x42, 0x03];

  static List<int> drawerKickBytes(int pin) {
    if (pin != 2 && pin != 5) throw ArgumentError.value(pin, 'pin');
    return [0x1B, 0x70, pin == 2 ? 0x00 : 0x01, 0x19, 0xFA];
  }

  List<int> buildSaleReceiptBytes({
    required Map<String, dynamic> receipt,
    required Map<String, dynamic> receiptSettings,
    required Map<String, dynamic> storeSettings,
    String? cashierName,
    bool openDrawerOnCash = false,
    int drawerKickPin = 2,
    bool allowDrawerKick = true,
  }) {
    final printerReceiptSettings = <String, dynamic>{
      ...receiptSettings,
      'tax_regime':
          receiptSettings['tax_regime'] ?? storeSettings['tax_regime'],
      'receipt_footer_text':
          receiptSettings['receipt_footer_text'] ??
          storeSettings['receipt_footer_text'] ??
          'Thank you for your purchase!',
    };
    final lines = saleReceiptLines(
      receipt: receipt,
      receiptSettings: printerReceiptSettings,
      storeSettings: storeSettings,
      cashierName: cashierName,
    );
    final bytes = _render(lines, centeredHeaders: 2);
    final sale = _sale(receipt);
    final payments = sale['payments'];
    final hasPhysicalCash =
        payments is List &&
        payments.whereType<Map>().any(
          (payment) =>
              '${payment['method']}'.toLowerCase() == 'cash' &&
              _paymentAppliedCentavos(payment) > 0,
        );
    if (allowDrawerKick && openDrawerOnCash && hasPhysicalCash) {
      bytes.addAll(drawerKickBytes(drawerKickPin));
    }
    return bytes;
  }

  List<String> saleReceiptLines({
    required Map<String, dynamic> receipt,
    required Map<String, dynamic> receiptSettings,
    Map<String, dynamic>? storeSettings,
    String? cashierName,
  }) {
    final sale = _sale(receipt);
    final items = sale['sale_items'] is List
        ? (sale['sale_items'] as List).whereType<Map>().toList()
        : const <Map>[];
    final payments = sale['payments'] is List
        ? (sale['payments'] as List).whereType<Map>().toList()
        : const <Map>[];
    final status = '${sale['status'] ?? receipt['status'] ?? 'completed'}'
        .toLowerCase();
    final refunds = receipt['refunds'] ?? sale['refunds'];
    final hasRefunds =
        refunds is List && refunds.isNotEmpty ||
        _number(receipt['refunded_amount'] ?? sale['refunded_amount']) > 0;
    final taxSnapshot = receipt['tax_snapshot'] is Map
        ? Map<String, dynamic>.from(receipt['tax_snapshot'] as Map)
        : const <String, dynamic>{};
    final receiptStoreSettings = receipt['store_settings'] is Map
        ? Map<String, dynamic>.from(receipt['store_settings'] as Map)
        : const <String, dynamic>{};
    final configuredStoreSettings = storeSettings ?? receiptStoreSettings;
    final taxRegime = _effectiveTaxRegime(
      sale: sale,
      receipt: receipt,
      storeSettings: configuredStoreSettings,
    );
    final vatRate = _configuredVatRate(
      sale: sale,
      receipt: receipt,
      taxSnapshot: taxSnapshot,
      storeSettings: configuredStoreSettings,
    );
    final vatEnabled = _vatEnabled(
      taxRegime: taxRegime,
      vatRate: vatRate,
      storeSettings: configuredStoreSettings,
      sale: sale,
      receipt: receipt,
      taxSnapshot: taxSnapshot,
    );
    final receiptTaxRegime = vatEnabled ? taxRegime : 'NON_VAT';
    final lines = <String>[
      if (status == 'voided') ..._centered('*** VOIDED RECEIPT ***'),
      if (status != 'voided' && hasRefunds)
        ..._centered('*** REFUND RECORD ***'),
      ..._centered('${receiptSettings['store_name'] ?? 'CA POS'}'),
      ..._wrappedCentered(receiptSettings['receipt_address']),
      if ('${receiptSettings['tin'] ?? ''}'.trim().isNotEmpty)
        ..._centered('TIN: ${receiptSettings['tin']}'),
      ..._centered(switch (receiptTaxRegime) {
        'VAT_REGISTERED' => 'VAT REGISTERED',
        'PERCENTAGE_TAX' => 'PERCENTAGE TAX',
        _ => 'NON-VAT',
      }),
      _rule(),
      _pair('Sale ID', sale['client_sale_id'] ?? receipt['client_sale_id']),
      _pair('Shift ID', sale['shift_uuid'] ?? sale['shift_id']),
      _pair('Date/Time', sale['sold_at'] ?? receipt['created_at']),
      _pair('Cashier', cashierName ?? sale['cashier_name']),
      if ('${sale['order_type'] ?? ''}'.trim().isNotEmpty)
        _pair('Order Type', switch ('${sale['order_type']}'.toLowerCase()) {
          'dine_in' => 'Dine-In',
          'take_out' => 'Take-Out',
          'delivery' => 'Delivery',
          _ => '${sale['order_type']}',
        }),
      if ('${sale['table_label'] ?? ''}'.trim().isNotEmpty &&
          '${sale['order_type']}'.toLowerCase() == 'dine_in')
        _pair('Table', sale['table_label']),
      _rule(),
      for (final item in items) ..._saleItemLines(item),
      _rule(),
      _pair('Subtotal', _moneyCentsOrPesos(sale, 'gross_centavos', 'subtotal')),
      if (_number(sale['sc_pwd_discount_centavos']) > 0)
        _pair(
          'SC/PWD Discount',
          _moneyFromCentavos(sale['sc_pwd_discount_centavos']),
          negative: true,
        ),
      if (_promoDiscountCentavos(sale) > 0)
        _pair(
          'Promo Discount',
          _moneyFromCentavos(_promoDiscountCentavos(sale)),
          negative: true,
        ),
      if (receiptTaxRegime == 'VAT_REGISTERED') ...[
        _pair(
          'VATable Sales',
          _receiptMoney(receipt, 'taxable_sales_total', 'taxableSalesCentavos'),
        ),
        _pair(
          '${_formatTaxRate(vatRate)}% VAT',
          _moneyCentsOrPesos(sale, 'vat_amount_centavos', 'vat_amount'),
        ),
        _pair(
          'VAT-Exempt Sales',
          _receiptMoney(
            receipt,
            'vat_exempt_sales_total',
            'vatExemptSalesCentavos',
          ),
        ),
      ],
      ..._boldPair(
        'NET TOTAL',
        _moneyCentsOrPesos(sale, 'net_centavos', 'grand_total'),
      ),
      if (_number(sale['sc_pwd_discount_centavos']) > 0) ...[
        _pair('SC/PWD ID', sale['sc_pwd_id']),
        _pair('SC/PWD Name', sale['sc_pwd_name']),
      ],
      if (payments.isNotEmpty) ...[
        _rule(),
        ...payments.map(
          (payment) => _pair(
            _tenderLabel('${payment['method'] ?? ''}'),
            _paymentAmount(payment),
          ),
        ),
        _pair(
          'Cash Tendered',
          _moneyFromCentavos(
            payments
                .where(
                  (payment) => '${payment['method']}'.toLowerCase() == 'cash',
                )
                .fold<int>(0, (sum, payment) => sum + _cashTendered(payment)),
          ),
        ),
        _pair(
          'Change Given',
          _moneyFromCentavos(
            payments
                .where(
                  (payment) => '${payment['method']}'.toLowerCase() == 'cash',
                )
                .fold<int>(0, (sum, payment) => sum + _cashChange(payment)),
          ),
        ),
      ],
      ..._loyaltyLines(sale, receipt),
      _rule(),
      ..._wrapped(
        receiptSettings['receipt_footer_text'] ??
            'Thank you for your purchase!',
      ),
    ];
    return lines.expand(_wrapLongLine).toList();
  }

  List<int> buildShiftReportBytes(
    Map<String, dynamic> report, {
    required bool isClosed,
    String? storeName,
  }) {
    final lines = <String>[
      ..._centered(
        isClosed ? 'Z-READING (CLOSED SNAPSHOT)' : 'X-READING (OPEN SHIFT)',
      ),
      ..._centered(storeName ?? report['store_name'] ?? 'CA POS'),
      _rule(),
      _pair(
        'Shift ID',
        report['shift_uuid'] ?? report['uuid'] ?? report['shift_id'],
      ),
      _pair('Opened', report['opened_at'] ?? report['started_at']),
      if (isClosed) _pair('Closed', report['closed_at']),
      _pair(
        'Authorized User',
        report['closed_by_user_id'] ?? report['authorized_user_id'],
      ),
      _pair(
        'Authorized Role',
        report['closed_by_role'] ?? report['authorized_role'],
      ),
      _rule(),
      _pair(
        'Opening Float',
        _reportMoney(
          report,
          ['openingFloatCentavos'],
          ['opening_cash', 'opening_float'],
        ),
      ),
      _pair(
        'Cash Sales In',
        _reportMoney(
          report,
          ['cashSalesInCentavos'],
          ['cash_sales_total', 'cash_total'],
        ),
      ),
      _pair(
        'Void Cash Out',
        _reportMoney(
          report,
          ['voidCashOutCentavos'],
          ['void_cash_out', 'void_cash_total'],
        ),
      ),
      _pair(
        'Refund Cash Out',
        _reportMoney(
          report,
          ['refundCashOutCentavos'],
          ['refund_cash_out', 'refund_cash_total'],
        ),
      ),
      _pair(
        'Petty Cash In',
        _reportMoney(report, ['pettyCashInCentavos'], ['petty_cash_in']),
      ),
      _pair(
        'Petty Cash Out',
        _reportMoney(report, ['pettyCashOutCentavos'], ['petty_cash_out']),
      ),
      _pair(
        'Expected Drawer Cash',
        _reportMoney(
          report,
          ['expectedCashCentavos'],
          ['expected_cash_total', 'expected_cash'],
        ),
      ),
      _pair(
        'Counted Cash',
        _reportMoney(
          report,
          ['countedCashCentavos'],
          ['actual_cash_total', 'actual_cash'],
        ),
      ),
      _pair(
        'Over / Short Variance',
        _reportMoney(
          report,
          ['varianceCents', 'variance_cents'],
          ['cash_variance_total', 'variance'],
        ),
      ),
      _rule(),
      _pair(
        'Net Sales',
        _reportMoney(
          report,
          ['netSalesCentavos'],
          ['net_sales', 'net_sales_total'],
        ),
      ),
      _pair(
        'GCash',
        _reportMoney(
          report,
          ['gcashCentavos'],
          ['gcash_total', 'gcash_sales_total'],
        ),
      ),
      _pair(
        'Maya',
        _reportMoney(
          report,
          ['mayaCentavos'],
          ['maya_total', 'maya_sales_total'],
        ),
      ),
      _pair(
        'Loyalty',
        _reportMoney(
          report,
          ['loyaltyCentavos'],
          ['loyalty_total', 'loyalty_sales_total'],
        ),
      ),
      _rule(),
      ..._wrapped(
        report['receipt_footer_text'] ?? 'Thank you for your purchase!',
      ),
    ];
    return _render(lines.expand(_wrapLongLine).toList(), centeredHeaders: 1);
  }

  List<int> buildTestPrintBytes({
    required String storeName,
    required DateTime timestamp,
  }) {
    final ruler = '1234567890' * ((columns / 10).ceil());
    final lines = <String>[
      ..._centered('CA POS TEST PRINT'),
      ..._centered(storeName),
      ..._centered('$paperWidthMm mm · $columns columns'),
      _rule(char: '-'),
      ruler.substring(0, columns),
      _rule(char: '-'),
      ..._centered(timestamp.toIso8601String()),
      '',
      '',
    ];
    return _render(lines, centeredHeaders: 1);
  }

  List<int> _render(List<String> lines, {int centeredHeaders = 0}) {
    final bytes = <int>[...initialize];
    for (var index = 0; index < lines.length; index++) {
      if (index < centeredHeaders) bytes.addAll(alignCenter);
      if (index == centeredHeaders) bytes.addAll(alignLeft);
      final isBoldLine = lines[index].startsWith('NET TOTAL');
      if (isBoldLine) bytes.addAll(boldOn);
      bytes.addAll(ascii.encode(_ascii(lines[index])));
      if (isBoldLine) bytes.addAll(boldOff);
      bytes.add(0x0A);
    }
    bytes.addAll([0x0A, 0x0A, 0x0A, ...feedAndCut]);
    return bytes;
  }

  List<String> _saleItemLines(Map item) {
    final name = '${item['product_name'] ?? item['name'] ?? 'Item'}'.trim();
    final quantity = _number(item['quantity']);
    final unitPrice = _number(item['unit_price']);
    final net = item['net_centavos'] is num
        ? _moneyFromCentavos(item['net_centavos'])
        : 'P ${_money(_number(item['line_total']))}';
    final price = _ascii(net);
    final nameWidth = math.max(1, columns - price.length - 1);
    final wrappedName = _wrap(name, nameWidth);
    final result = <String>[
      '${_ascii(quantity.toString())} x P ${_money(unitPrice)}',
      for (var index = 0; index < wrappedName.length; index++)
        index == wrappedName.length - 1
            ? '${wrappedName[index].padRight(nameWidth)} $price'
            : wrappedName[index],
    ];
    final note = '${item['item_note'] ?? ''}'.trim();
    if (note.isNotEmpty) result.addAll(_wrap('  Note: $note', columns));
    final lineDiscount = _number(item['line_discount_centavos']);
    final cartDiscount = _number(item['allocated_cart_discount_centavos']);
    if (lineDiscount > 0) {
      result.add(
        _pair(
          '  Line discount',
          _moneyFromCentavos(lineDiscount),
          negative: true,
        ),
      );
    }
    if (cartDiscount > 0) {
      result.add(
        _pair(
          '  Promo discount',
          _moneyFromCentavos(cartDiscount),
          negative: true,
        ),
      );
    }
    return result;
  }

  List<String> _loyaltyLines(
    Map<String, dynamic> sale,
    Map<String, dynamic> receipt,
  ) {
    final loyalty = sale['receipt_loyalty'] ?? receipt['loyalty'];
    final points =
        sale['receipt_loyalty_points'] ?? receipt['receipt_loyalty_points'];
    if (loyalty is Map) {
      return [
        _rule(),
        _fit('LOYALTY'),
        _pair('Customer', loyalty['customer_name'] ?? loyalty['name']),
        _pair('Earned', loyalty['stamps_earned']),
        _pair('Redeemed', loyalty['stamps_redeemed']),
        _pair('New Balance', loyalty['stamps_balance']),
      ];
    }
    if (points is Map) {
      return [
        _rule(),
        _fit('LOYALTY POINTS'),
        _pair('Customer', points['customer_name'] ?? points['name']),
        _pair('Earned', points['points_earned']),
        _pair('Redeemed', points['points_redeemed']),
        _pair('New Balance', points['points_balance']),
      ];
    }
    return const [];
  }

  List<String> _boldPair(String label, String value) => [_pair(label, value)];

  String _pair(String label, dynamic value, {bool negative = false}) {
    final formattedValue = _ascii(value ?? '—');
    final right = negative ? '-$formattedValue' : formattedValue;
    final left = _ascii(label);
    final gap = columns - left.length - right.length;
    if (gap < 1) {
      final wrapped = _wrap(left, math.max(1, columns - right.length - 1));
      return '${wrapped.last.padRight(columns - right.length - 1)} $right';
    }
    return '${left.padRight(left.length + gap)}$right';
  }

  List<String> _centered(dynamic value) => _wrap(_ascii(value), columns)
      .map(
        (line) => line.padLeft((columns + line.length) ~/ 2).padRight(columns),
      )
      .toList();

  List<String> _wrappedCentered(dynamic value) =>
      value == null ? const [] : _centered(value);

  List<String> _wrapped(dynamic value) =>
      value == null ? const [] : _wrap(_ascii(value), columns);

  List<String> _wrapLongLine(String line) => _wrap(_ascii(line), columns);

  List<String> _wrap(String value, int width) {
    final words = _ascii(value)
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty);
    final lines = <String>[];
    var current = '';
    for (final word in words) {
      if (word.length > width) {
        if (current.isNotEmpty) {
          lines.add(current);
          current = '';
        }
        for (var start = 0; start < word.length; start += width) {
          lines.add(
            word.substring(start, math.min(start + width, word.length)),
          );
        }
      } else if (current.isEmpty) {
        current = word;
      } else if (current.length + word.length + 1 <= width) {
        current = '$current $word';
      } else {
        lines.add(current);
        current = word;
      }
    }
    if (current.isNotEmpty || lines.isEmpty) lines.add(current);
    return lines;
  }

  String _rule({String char = '-'}) => char * columns;

  String _fit(dynamic value) {
    final text = _ascii(value ?? '');
    return text.length <= columns
        ? text.padRight(columns)
        : text.substring(0, columns);
  }

  String _money(double value) => value.toStringAsFixed(2);

  String _moneyFromCentavos(dynamic value) =>
      'P ${(_number(value) / 100).toStringAsFixed(2)}';

  String _moneyCentsOrPesos(
    Map<String, dynamic> source,
    String centsKey,
    String pesosKey,
  ) => source[centsKey] is num
      ? _moneyFromCentavos(source[centsKey])
      : 'P ${_money(_number(source[pesosKey]))}';

  String _receiptMoney(
    Map<String, dynamic> receipt,
    String pesoKey,
    String centsKey,
  ) => receipt[centsKey] is num
      ? _moneyFromCentavos(receipt[centsKey])
      : 'P ${_money(_number(receipt[pesoKey]))}';

  String _reportMoney(
    Map<String, dynamic> report,
    List<String> centsKeys,
    List<String> pesoKeys,
  ) {
    for (final key in centsKeys) {
      if (report[key] is num) return _moneyFromCentavos(report[key]);
    }
    for (final key in pesoKeys) {
      if (report[key] is num) return 'P ${_money(_number(report[key]))}';
    }
    return 'P 0.00';
  }

  int _promoDiscountCentavos(Map<String, dynamic> sale) {
    final explicit = sale['promo_discount_centavos'];
    if (explicit is num) return explicit.round();
    final allDiscount = sale['discount_centavos'] is num
        ? (sale['discount_centavos'] as num).round()
        : (sale['discount_amount'] is num
              ? ((_number(sale['discount_amount'])) * 100).round()
              : 0);
    final scPwd = sale['sc_pwd_discount_centavos'] is num
        ? (sale['sc_pwd_discount_centavos'] as num).round()
        : 0;
    return math.max(0, allDiscount - scPwd);
  }

  int _paymentAppliedCentavos(Map payment) {
    final value = payment['applied_centavos'];
    return value is num
        ? value.round()
        : (_number(payment['amount']) * 100).round();
  }

  int _cashTendered(Map payment) {
    final value = payment['tendered_centavos'];
    return value is num
        ? value.round()
        : (_number(payment['amount_tendered'] ?? payment['amount']) * 100)
              .round();
  }

  int _cashChange(Map payment) {
    final value = payment['change_centavos'];
    return value is num
        ? value.round()
        : (_number(payment['change_amount']) * 100).round();
  }

  String _paymentAmount(Map payment) =>
      _moneyFromCentavos(_paymentAppliedCentavos(payment));

  String _tenderLabel(String method) => switch (method.toLowerCase()) {
    'gcash' => 'GCASH',
    'maya' => 'MAYA',
    'bank_transfer' => 'BANK TRANSFER',
    'loyalty_points' => 'LOYALTY POINTS',
    _ => method.toUpperCase(),
  };

  Map<String, dynamic> _sale(Map<String, dynamic> receipt) {
    final value = receipt['sale'];
    return value is Map ? Map<String, dynamic>.from(value) : receipt;
  }

  double _number(dynamic value) =>
      value is num ? value.toDouble() : double.tryParse('$value') ?? 0;

  String _effectiveTaxRegime({
    required Map<String, dynamic> sale,
    required Map<String, dynamic> receipt,
    required Map<String, dynamic> storeSettings,
  }) {
    final saleSnapshot = sale['tax_snapshot'] is Map
        ? Map<String, dynamic>.from(sale['tax_snapshot'] as Map)
        : const <String, dynamic>{};
    final receiptSnapshot = receipt['tax_snapshot'] is Map
        ? Map<String, dynamic>.from(receipt['tax_snapshot'] as Map)
        : const <String, dynamic>{};
    for (final source in [
      storeSettings,
      sale,
      receipt,
      saleSnapshot,
      receiptSnapshot,
    ]) {
      final value = source['tax_regime'];
      if (value != null) return '$value';
    }
    if (storeSettings['vat_registered'] == true ||
        sale['vat_registered'] == true ||
        receipt['vat_registered'] == true) {
      return 'VAT_REGISTERED';
    }
    return 'NON_VAT';
  }

  double _configuredVatRate({
    required Map<String, dynamic> sale,
    required Map<String, dynamic> receipt,
    required Map<String, dynamic> taxSnapshot,
    required Map<String, dynamic> storeSettings,
  }) {
    final saleSnapshot = sale['tax_snapshot'] is Map
        ? Map<String, dynamic>.from(sale['tax_snapshot'] as Map)
        : const <String, dynamic>{};
    for (final source in [
      storeSettings,
      sale,
      receipt,
      taxSnapshot,
      saleSnapshot,
    ]) {
      for (final key in ['vat_rate', 'tax_rate']) {
        if (source[key] != null) return _number(source[key]);
      }
    }
    return 12.0;
  }

  bool _vatEnabled({
    required String taxRegime,
    required double vatRate,
    required Map<String, dynamic> storeSettings,
    required Map<String, dynamic> sale,
    required Map<String, dynamic> receipt,
    required Map<String, dynamic> taxSnapshot,
  }) {
    if (taxRegime != 'VAT_REGISTERED' || vatRate <= 0) return false;
    for (final source in [storeSettings, sale, receipt, taxSnapshot]) {
      if (source.containsKey('vat_registered') &&
          source['vat_registered'] == false) {
        return false;
      }
      if ('${source['tax_regime'] ?? ''}' == 'NON_VAT') return false;
      if (source['non_vat'] == true) return false;
    }
    return true;
  }

  String _formatTaxRate(double value) {
    if (value == value.roundToDouble()) return value.toInt().toString();
    return value
        .toStringAsFixed(10)
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '');
  }

  String _ascii(dynamic value) {
    final source = '$value'
        .replaceAll('₱', 'P')
        .replaceAll('PHP', 'PHP')
        .replaceAll('–', '-')
        .replaceAll('—', '-')
        .replaceAll('’', "'")
        .replaceAll('“', '"')
        .replaceAll('”', '"')
        .replaceAll('·', ' ')
        .replaceAll('\u00A0', ' ');
    return String.fromCharCodes(
      source.runes.where(
        (rune) => rune >= 0x20 && rune <= 0x7E || rune == 0x0A,
      ),
    );
  }
}
