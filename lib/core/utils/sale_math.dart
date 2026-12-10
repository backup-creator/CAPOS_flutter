import '../accounting/accounting.dart' as accounting;

class CartLine {
  const CartLine({required this.unitPrice, required this.quantity});

  final double unitPrice;
  final double quantity;

  double get total => (unitPrice * quantity * 100).round() / 100;
}

double subtotalOf(Iterable<CartLine> lines) =>
    (lines.fold<double>(0, (total, line) => total + line.total) * 100).round() /
    100;

double seniorPwdDiscount(double subtotal) =>
    (subtotal * .20 * 100).round() / 100;

double vatInclusiveComponent(double taxInclusiveAmount, {double rate = .12}) {
  if (taxInclusiveAmount < 0 || rate <= 0) {
    throw ArgumentError(
      'Tax-inclusive amount must be non-negative and VAT rate positive.',
    );
  }
  return taxInclusiveAmount * rate / (1 + rate);
}

double grandTotal({required double subtotal, double discount = 0}) =>
    (subtotal - discount).clamp(0, double.infinity).toDouble();

class SaleTaxLine {
  const SaleTaxLine({required this.amount, required this.taxCategory});

  final double amount;
  final String taxCategory;
}

class SaleTaxBreakdown {
  const SaleTaxBreakdown({
    required this.subtotal,
    required this.discountAmount,
    required this.grandTotal,
    required this.taxableSalesTotal,
    required this.vatAmount,
    required this.vatExemptSalesTotal,
    required this.zeroRatedSalesTotal,
    required this.seniorPwdDiscountAmount,
    required this.isVatRegistered,
    this.taxRegime,
    this.accountantReviewRequired = false,
    this.lineBreakdowns = const [],
  });

  final double subtotal;
  final double discountAmount;
  final double grandTotal;
  final double taxableSalesTotal;
  final double vatAmount;
  final double vatExemptSalesTotal;
  final double zeroRatedSalesTotal;
  final double seniorPwdDiscountAmount;
  final bool isVatRegistered;
  final accounting.TaxRegime? taxRegime;
  final bool accountantReviewRequired;
  final List<accounting.TaxLineBreakdown> lineBreakdowns;

  Map<String, dynamic> toJson() => {
    'taxable_sales_total': taxableSalesTotal,
    'vat_amount': vatAmount,
    'vat_exempt_sales_total': vatExemptSalesTotal,
    'zero_rated_sales_total': zeroRatedSalesTotal,
    'senior_pwd_discount_amount': seniorPwdDiscountAmount,
    'non_vat': !isVatRegistered,
    if (taxRegime != null) 'tax_regime': taxRegime!.name,
    'accountant_review_required': accountantReviewRequired,
  };
}

class ReceiptTaxLine {
  const ReceiptTaxLine({
    required this.lineIndex,
    required this.grossCentavos,
    required this.taxCategory,
    required this.scPwdEligible,
    this.lineDiscountCentavos = 0,
    this.allocatedCartDiscountCentavos = 0,
  });

  final int lineIndex;
  final int grossCentavos;
  final String taxCategory;
  final bool scPwdEligible;
  final int lineDiscountCentavos;
  final int allocatedCartDiscountCentavos;
}

SaleTaxBreakdown calculateReceiptTaxBreakdown({
  required Iterable<ReceiptTaxLine> lines,
  required accounting.TaxRegime regime,
  required double vatRate,
  required bool seniorPwd,
}) {
  if (!vatRate.isFinite || vatRate <= 0 || vatRate > 100) {
    throw ArgumentError.value(vatRate, 'vatRate', 'Must be between 0 and 100');
  }
  final sourceLines = lines.toList();
  final calculation = accounting.calculateScPwd(
    regime: regime,
    vatRateBasisPoints: (vatRate * 100).round(),
    lines: [
      for (final line in sourceLines)
        accounting.TaxLine(
          lineIndex: line.lineIndex,
          grossCents: line.grossCentavos,
          scPwdEligible: seniorPwd && line.scPwdEligible,
          taxCategory: line.taxCategory,
          lineDiscountCents: line.lineDiscountCentavos,
          allocatedCartDiscountCents: line.allocatedCartDiscountCentavos,
        ),
    ],
  );
  final scPwdDiscount = calculation.lineBreakdowns.fold<int>(
    0,
    (total, line) => total + line.scPwdDiscountCents,
  );
  return SaleTaxBreakdown(
    subtotal: calculation.subtotalCents / 100,
    discountAmount: calculation.discountCents / 100,
    grandTotal: calculation.totalCents / 100,
    taxableSalesTotal: calculation.vatableSalesCents / 100,
    vatAmount: calculation.vatCents / 100,
    vatExemptSalesTotal: calculation.vatExemptSalesCents / 100,
    zeroRatedSalesTotal: calculation.zeroRatedSalesCents / 100,
    seniorPwdDiscountAmount: scPwdDiscount / 100,
    isVatRegistered: regime == accounting.TaxRegime.vatRegistered,
    taxRegime: regime,
    accountantReviewRequired: calculation.accountantReviewRequired,
    lineBreakdowns: calculation.lineBreakdowns,
  );
}

SaleTaxBreakdown calculateSaleTaxBreakdown({
  required Iterable<SaleTaxLine> lines,
  required bool vatRegistered,
  required double vatRate,
  bool seniorPwd = false,
  double otherDiscount = 0,
}) {
  double roundMoney(double value) => (value * 100).round() / 100;
  final values = lines.toList();
  final subtotal = roundMoney(
    values.fold<double>(0, (total, line) => total + line.amount),
  );
  if (!vatRegistered) {
    final seniorDiscount = seniorPwd ? roundMoney(subtotal * .2) : 0.0;
    final discount = (seniorDiscount + otherDiscount)
        .clamp(0, subtotal)
        .toDouble();
    return SaleTaxBreakdown(
      subtotal: subtotal,
      discountAmount: roundMoney(discount),
      grandTotal: roundMoney(subtotal - discount),
      taxableSalesTotal: 0,
      vatAmount: 0,
      vatExemptSalesTotal: 0,
      zeroRatedSalesTotal: 0,
      seniorPwdDiscountAmount: seniorDiscount,
      isVatRegistered: false,
    );
  }
  if (!vatRate.isFinite || vatRate <= 0) {
    throw ArgumentError.value(vatRate, 'vatRate', 'Must be greater than zero');
  }

  var taxable = 0.0;
  var vat = 0.0;
  var exempt = 0.0;
  var zeroRated = 0.0;
  var seniorDiscount = 0.0;
  for (final line in values) {
    switch (line.taxCategory) {
      case 'standard':
        final lineVat = roundMoney(
          vatInclusiveComponent(line.amount, rate: vatRate / 100),
        );
        final taxableBase = roundMoney(line.amount - lineVat);
        if (seniorPwd) {
          seniorDiscount += roundMoney(taxableBase * .2);
          exempt += roundMoney(taxableBase * .8);
        } else {
          taxable += taxableBase;
          vat += lineVat;
        }
      case 'exempt':
        exempt += line.amount;
      case 'zero_rated':
        zeroRated += line.amount;
      default:
        throw ArgumentError.value(
          line.taxCategory,
          'taxCategory',
          'Must be standard, exempt, or zero_rated',
        );
    }
  }

  final beforeOtherDiscount = taxable + vat + exempt + zeroRated;
  final appliedOtherDiscount = otherDiscount
      .clamp(0, beforeOtherDiscount)
      .toDouble();
  final factor = beforeOtherDiscount <= 0
      ? 1.0
      : (beforeOtherDiscount - appliedOtherDiscount) / beforeOtherDiscount;
  taxable = roundMoney(taxable * factor);
  vat = roundMoney(vat * factor);
  exempt = roundMoney(exempt * factor);
  zeroRated = roundMoney(zeroRated * factor);
  seniorDiscount = roundMoney(seniorDiscount);
  final total = roundMoney(taxable + vat + exempt + zeroRated);
  return SaleTaxBreakdown(
    subtotal: subtotal,
    discountAmount: roundMoney(subtotal - total),
    grandTotal: total,
    taxableSalesTotal: taxable,
    vatAmount: vat,
    vatExemptSalesTotal: exempt,
    zeroRatedSalesTotal: zeroRated,
    seniorPwdDiscountAmount: seniorDiscount,
    isVatRegistered: true,
  );
}
