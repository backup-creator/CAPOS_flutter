enum TenderMethod { cash, gcash, maya, bank, loyaltyPoints }

enum DrawerMovementType {
  openingFloat,
  saleCashIn,
  voidCashOut,
  refundCashOut,
  pettyCashIn,
  pettyCashOut,
}

enum ShiftStatus { open, closed }

enum SaleStatus { completed, voided }

enum SettlementStatus { pending, confirmed }

enum StockDisposition { restock, damaged }

enum TaxRegime { vatRegistered, nonVat, percentageTax }

String paymentMethodApiCode(TenderMethod method) => switch (method) {
  TenderMethod.cash => 'cash',
  TenderMethod.gcash => 'gcash',
  TenderMethod.maya => 'maya',
  TenderMethod.bank => 'bank_transfer',
  TenderMethod.loyaltyPoints => 'loyalty_points',
};

int centsFromPesos(num amount) => (amount * 100).round();

double pesosFromCents(int cents) => cents / 100;

class PaymentInput {
  const PaymentInput({
    required this.id,
    required this.method,
    required this.tenderedCents,
  });

  final String id;
  final TenderMethod method;
  final int tenderedCents;
}

class PaymentAllocation {
  const PaymentAllocation({
    required this.paymentId,
    required this.method,
    required this.tenderedCents,
    required this.appliedCents,
    required this.changeGivenCents,
  });

  final String paymentId;
  final TenderMethod method;
  final int tenderedCents;
  final int appliedCents;
  final int changeGivenCents;
}

List<PaymentAllocation> allocatePayments({
  required String saleId,
  required int totalCents,
  required List<PaymentInput> payments,
}) {
  if (saleId.isEmpty || totalCents < 0) {
    throw ArgumentError('A sale ID and non-negative total are required.');
  }
  final ids = <String>{};
  var remaining = totalCents;
  final allocations = <PaymentAllocation>[];
  for (final payment in payments) {
    if (payment.id.isEmpty ||
        !ids.add(payment.id) ||
        payment.tenderedCents < 0) {
      throw ArgumentError('Payment IDs must be unique and amounts valid.');
    }
    if (payment.method != TenderMethod.cash &&
        payment.tenderedCents > remaining) {
      throw ArgumentError('Non-cash tender cannot exceed the remaining due.');
    }
    final applied = payment.tenderedCents < remaining
        ? payment.tenderedCents
        : remaining;
    final change = payment.method == TenderMethod.cash
        ? payment.tenderedCents - applied
        : 0;
    allocations.add(
      PaymentAllocation(
        paymentId: payment.id,
        method: payment.method,
        tenderedCents: payment.tenderedCents,
        appliedCents: applied,
        changeGivenCents: change,
      ),
    );
    remaining -= applied;
  }
  if (remaining > 0) throw ArgumentError('Payments do not cover the sale.');
  return allocations;
}

class DrawerMovement {
  const DrawerMovement({
    required this.eventKey,
    required this.shiftId,
    required this.type,
    required this.amountCents,
  });

  final String eventKey;
  final String shiftId;
  final DrawerMovementType type;
  final int amountCents;
}

List<DrawerMovement> saleCashMovements({
  required String saleId,
  required String shiftId,
  required List<PaymentAllocation> payments,
}) => [
  for (final payment in payments)
    if (payment.method == TenderMethod.cash && payment.appliedCents > 0)
      DrawerMovement(
        eventKey: 'sale:$saleId:payment:${payment.paymentId}:cash_in',
        shiftId: shiftId,
        type: DrawerMovementType.saleCashIn,
        amountCents: payment.appliedCents,
      ),
];

List<DrawerMovement> voidCashMovements({
  required String saleId,
  required String shiftId,
  required List<PaymentAllocation> payments,
}) => [
  for (final payment in payments)
    if (payment.method == TenderMethod.cash && payment.appliedCents > 0)
      DrawerMovement(
        eventKey: 'void:$saleId:payment:${payment.paymentId}:cash_out',
        shiftId: shiftId,
        type: DrawerMovementType.voidCashOut,
        amountCents: -payment.appliedCents,
      ),
];

class DrawerLedger {
  final List<DrawerMovement> _movements = [];
  final Set<String> _eventKeys = {};
  final Set<String> _closedShifts = {};
  final Set<String> _openingFloatShifts = {};
  final Map<String, int> _zSnapshots = {};

  List<DrawerMovement> get movements => List.unmodifiable(_movements);

  bool add(DrawerMovement movement) {
    if (movement.eventKey.isEmpty) {
      throw StateError('Drawer event is invalid or its shift is closed.');
    }
    if (_eventKeys.contains(movement.eventKey)) return false;
    if (_closedShifts.contains(movement.shiftId)) {
      throw StateError('Drawer event is invalid or its shift is closed.');
    }
    if (movement.type == DrawerMovementType.openingFloat &&
        (_openingFloatShifts.contains(movement.shiftId) ||
            movement.amountCents < 0)) {
      throw StateError('A shift can have only one non-negative opening float.');
    }
    _eventKeys.add(movement.eventKey);
    _movements.add(movement);
    if (movement.type == DrawerMovementType.openingFloat) {
      _openingFloatShifts.add(movement.shiftId);
    }
    return true;
  }

  bool addOpeningFloat(String shiftId, int amountCents) => add(
    DrawerMovement(
      eventKey: 'shift:$shiftId:opening_float',
      shiftId: shiftId,
      type: DrawerMovementType.openingFloat,
      amountCents: amountCents,
    ),
  );

  int balance(String shiftId) => _movements
      .where((movement) => movement.shiftId == shiftId)
      .fold(0, (total, movement) => total + movement.amountCents);

  int closeShift(String shiftId) {
    if (_closedShifts.contains(shiftId)) return _zSnapshots[shiftId]!;
    final snapshot = balance(shiftId);
    _zSnapshots[shiftId] = snapshot;
    _closedShifts.add(shiftId);
    return snapshot;
  }

  int? zSnapshot(String shiftId) => _zSnapshots[shiftId];
}

class SaleRecord {
  const SaleRecord({
    required this.id,
    required this.shiftId,
    required this.status,
    required this.netAmountCents,
  });

  final String id;
  final String? shiftId;
  final SaleStatus status;
  final int netAmountCents;
}

int netSalesCents(Iterable<SaleRecord> sales) => sales
    .where((sale) => sale.status == SaleStatus.completed)
    .fold(0, (total, sale) => total + sale.netAmountCents);

bool canVoidSale({
  required String? saleShiftId,
  required String currentShiftId,
  required ShiftStatus originalShiftStatus,
}) =>
    saleShiftId != null &&
    saleShiftId == currentShiftId &&
    originalShiftStatus == ShiftStatus.open;

class VerifiedUser {
  const VerifiedUser({required this.id, required this.role});

  final String id;
  final String role;
}

class AuthorizationRecord {
  AuthorizationRecord.fromVerifiedUser({
    required VerifiedUser user,
    required this.reason,
    required this.authorizedAt,
  }) : authorizedByUserId = user.id,
       authorizedByRole = user.role {
    if (user.id.isEmpty || user.role.isEmpty || reason.trim().isEmpty) {
      throw ArgumentError('Verified user and reason are required.');
    }
  }

  final String authorizedByUserId;
  final String authorizedByRole;
  final String reason;
  final DateTime authorizedAt;

  Map<String, Object> toJson() => {
    'authorized_by_user_id': authorizedByUserId,
    'authorized_by_role': authorizedByRole,
    'reason': reason,
    'authorized_at': authorizedAt.toUtc().toIso8601String(),
  };
}

class RefundLine {
  const RefundLine({
    required this.lineId,
    required this.quantity,
    required this.amountCents,
  });

  final String lineId;
  final int quantity;
  final int amountCents;
}

class RefundRequest {
  const RefundRequest({
    required this.id,
    required this.settlementId,
    required this.shiftId,
    required this.lineId,
    required this.quantity,
    required this.amountCents,
    required this.method,
    required this.status,
    required this.stockDisposition,
  });

  final String id;
  final String settlementId;
  final String shiftId;
  final String lineId;
  final int quantity;
  final int amountCents;
  final TenderMethod method;
  final SettlementStatus status;
  final StockDisposition stockDisposition;
}

class TenderSettlement {
  const TenderSettlement({
    required this.eventKey,
    required this.method,
    required this.amountCents,
  });

  final String eventKey;
  final TenderMethod method;
  final int amountCents;
}

class RefundBook {
  RefundBook({required this.originalLines, required this.drawer});

  final Map<String, RefundLine> originalLines;
  final DrawerLedger drawer;
  final Map<String, RefundRequest> _refunds = {};
  final Map<String, int> _refundedQuantities = {};
  final Map<String, int> _refundedAmounts = {};
  final Set<String> _settlementIds = {};
  final Set<String> _settlementEvents = {};
  final List<TenderSettlement> tenderSettlements = [];

  RefundRequest create(RefundRequest refund) {
    if (_refunds.containsKey(refund.id)) {
      final existing = _refunds[refund.id]!;
      if (existing.settlementId == refund.settlementId &&
          existing.shiftId == refund.shiftId &&
          existing.lineId == refund.lineId &&
          existing.quantity == refund.quantity &&
          existing.amountCents == refund.amountCents &&
          existing.method == refund.method &&
          existing.status == refund.status &&
          existing.stockDisposition == refund.stockDisposition) {
        return existing;
      }
      throw StateError('Refund ID was already used for a different request.');
    }
    if (_settlementIds.contains(refund.settlementId)) {
      throw StateError('Settlement ID was already used.');
    }
    final original = originalLines[refund.lineId];
    if (original == null ||
        refund.id.isEmpty ||
        refund.settlementId.isEmpty ||
        refund.quantity <= 0 ||
        refund.amountCents <= 0 ||
        refund.quantity + (_refundedQuantities[refund.lineId] ?? 0) >
            original.quantity ||
        refund.amountCents + (_refundedAmounts[refund.lineId] ?? 0) >
            original.amountCents) {
      throw StateError(
        'Refund exceeds the remaining refundable quantity/value.',
      );
    }
    if (refund.status == SettlementStatus.confirmed) {
      _postSettlement(refund);
    }
    _refundedQuantities.update(
      refund.lineId,
      (quantity) => quantity + refund.quantity,
      ifAbsent: () => refund.quantity,
    );
    _refundedAmounts.update(
      refund.lineId,
      (amount) => amount + refund.amountCents,
      ifAbsent: () => refund.amountCents,
    );
    _refunds[refund.id] = refund;
    _settlementIds.add(refund.settlementId);
    return refund;
  }

  bool confirm(String refundId) {
    final refund = _refunds[refundId];
    if (refund == null) throw StateError('Refund was not found.');
    if (refund.status == SettlementStatus.confirmed) return false;
    final confirmed = RefundRequest(
      id: refund.id,
      settlementId: refund.settlementId,
      shiftId: refund.shiftId,
      lineId: refund.lineId,
      quantity: refund.quantity,
      amountCents: refund.amountCents,
      method: refund.method,
      status: SettlementStatus.confirmed,
      stockDisposition: refund.stockDisposition,
    );
    _postSettlement(confirmed);
    _refunds[refundId] = confirmed;
    return true;
  }

  void _postSettlement(RefundRequest refund) {
    final eventKey =
        'refund:${refund.id}:settlement:${refund.settlementId}:cash_out';
    if (refund.method == TenderMethod.cash) {
      if (!_settlementEvents.contains(eventKey)) {
        drawer.add(
          DrawerMovement(
            eventKey: eventKey,
            shiftId: refund.shiftId,
            type: DrawerMovementType.refundCashOut,
            amountCents: -refund.amountCents,
          ),
        );
        _settlementEvents.add(eventKey);
      }
    } else {
      final tenderKey =
          'refund:${refund.id}:settlement:${refund.settlementId}:tender_out';
      if (_settlementEvents.add(tenderKey)) {
        tenderSettlements.add(
          TenderSettlement(
            eventKey: tenderKey,
            method: refund.method,
            amountCents: -refund.amountCents,
          ),
        );
      }
    }
  }
}

class DiscountLine {
  const DiscountLine({required this.lineIndex, required this.amountCents});

  final int lineIndex;
  final int amountCents;
}

Map<int, int> allocateDiscountLargestRemainder({
  required int discountCents,
  required List<DiscountLine> lines,
}) {
  if (discountCents < 0 || lines.any((line) => line.amountCents < 0)) {
    throw ArgumentError('Discount and line amounts must be non-negative.');
  }
  final total = lines.fold<int>(0, (sum, line) => sum + line.amountCents);
  if (discountCents > total || (discountCents > 0 && total == 0)) {
    throw ArgumentError('Discount cannot exceed the eligible line total.');
  }
  final allocations = <int, int>{};
  final remainders = <({int lineIndex, int remainder})>[];
  var allocated = 0;
  for (final line in lines) {
    if (allocations.containsKey(line.lineIndex)) {
      throw ArgumentError('Line indexes must be unique.');
    }
    final numerator = discountCents * line.amountCents;
    final base = total == 0 ? 0 : numerator ~/ total;
    allocations[line.lineIndex] = base;
    allocated += base;
    remainders.add((
      lineIndex: line.lineIndex,
      remainder: total == 0 ? 0 : numerator % total,
    ));
  }
  remainders.sort((a, b) {
    final byRemainder = b.remainder.compareTo(a.remainder);
    return byRemainder != 0 ? byRemainder : a.lineIndex.compareTo(b.lineIndex);
  });
  for (var index = 0; index < discountCents - allocated; index++) {
    final lineIndex = remainders[index].lineIndex;
    allocations[lineIndex] = allocations[lineIndex]! + 1;
  }
  return allocations;
}

class TaxLine {
  const TaxLine({
    required this.lineIndex,
    required this.grossCents,
    required this.scPwdEligible,
    this.taxCategory = 'standard',
    this.lineDiscountCents = 0,
    this.allocatedCartDiscountCents = 0,
  });

  final int lineIndex;
  final int grossCents;
  final bool scPwdEligible;
  final String taxCategory;
  final int lineDiscountCents;
  final int allocatedCartDiscountCents;
}

class TaxLineBreakdown {
  const TaxLineBreakdown({
    required this.lineIndex,
    required this.grossCents,
    required this.lineDiscountCents,
    required this.allocatedCartDiscountCents,
    required this.scPwdDiscountCents,
    required this.vatExemptCents,
    required this.vatableCents,
    required this.zeroRatedCents,
    required this.vatCents,
    required this.netCents,
  });

  final int lineIndex;
  final int grossCents;
  final int lineDiscountCents;
  final int allocatedCartDiscountCents;
  final int scPwdDiscountCents;
  final int vatExemptCents;
  final int vatableCents;
  final int zeroRatedCents;
  final int vatCents;
  final int netCents;
}

class ScPwdBreakdown {
  const ScPwdBreakdown({
    required this.subtotalCents,
    required this.discountCents,
    required this.vatableSalesCents,
    required this.vatExemptSalesCents,
    required this.zeroRatedSalesCents,
    required this.vatCents,
    required this.totalCents,
    required this.accountantReviewRequired,
    required this.lineBreakdowns,
  });

  final int subtotalCents;
  final int discountCents;
  final int vatableSalesCents;
  final int vatExemptSalesCents;
  final int zeroRatedSalesCents;
  final int vatCents;
  final int totalCents;
  final bool accountantReviewRequired;
  final List<TaxLineBreakdown> lineBreakdowns;
}

ScPwdBreakdown calculateScPwd({
  required TaxRegime regime,
  required List<TaxLine> lines,
  int vatRateBasisPoints = 1200,
}) {
  final taxLines = lines.toList();
  if (vatRateBasisPoints <= 0 ||
      taxLines.any(
        (line) =>
            line.grossCents < 0 ||
            line.lineDiscountCents < 0 ||
            line.allocatedCartDiscountCents < 0 ||
            line.lineDiscountCents + line.allocatedCartDiscountCents >
                line.grossCents,
      )) {
    throw ArgumentError('Tax rate and line amounts must be valid.');
  }
  var discount = 0;
  var vat = 0;
  var total = 0;
  var taxable = 0;
  var exempt = 0;
  var zeroRated = 0;
  final lineBreakdowns = <TaxLineBreakdown>[];
  for (final line in taxLines) {
    final manualDiscount =
        line.lineDiscountCents + line.allocatedCartDiscountCents;
    final afterManualDiscount = line.grossCents - manualDiscount;
    var scPwdDiscount = 0;
    var lineVat = 0;
    var lineExempt = 0;
    var lineTaxable = 0;
    var lineZeroRated = 0;
    var lineNet = afterManualDiscount;

    if (regime == TaxRegime.vatRegistered) {
      switch (line.taxCategory) {
        case 'standard':
          final base =
              (afterManualDiscount * 10000 +
                  (10000 + vatRateBasisPoints) ~/ 2) ~/
              (10000 + vatRateBasisPoints);
          final extractedVat = afterManualDiscount - base;
          if (line.scPwdEligible) {
            scPwdDiscount = (base * 20 + 50) ~/ 100;
            lineExempt = base - scPwdDiscount;
            lineNet = lineExempt;
          } else {
            lineTaxable = base;
            lineVat = extractedVat;
            lineNet = base;
          }
        case 'exempt':
          if (line.scPwdEligible) {
            scPwdDiscount = (afterManualDiscount * 20 + 50) ~/ 100;
          }
          lineExempt = afterManualDiscount - scPwdDiscount;
          lineNet = lineExempt;
        case 'zero_rated':
          if (line.scPwdEligible) {
            scPwdDiscount = (afterManualDiscount * 20 + 50) ~/ 100;
          }
          lineZeroRated = afterManualDiscount - scPwdDiscount;
          lineNet = lineZeroRated;
        default:
          throw ArgumentError.value(
            line.taxCategory,
            'taxCategory',
            'Must be standard, exempt, or zero_rated',
          );
      }
    } else if (line.scPwdEligible) {
      scPwdDiscount = (afterManualDiscount * 20 + 50) ~/ 100;
      lineNet = afterManualDiscount - scPwdDiscount;
    }

    discount += manualDiscount + scPwdDiscount;
    vat += lineVat;
    taxable += lineTaxable;
    exempt += lineExempt;
    zeroRated += lineZeroRated;
    total += lineNet + lineVat;
    lineBreakdowns.add(
      TaxLineBreakdown(
        lineIndex: line.lineIndex,
        grossCents: line.grossCents,
        lineDiscountCents: line.lineDiscountCents,
        allocatedCartDiscountCents: line.allocatedCartDiscountCents,
        scPwdDiscountCents: scPwdDiscount,
        vatExemptCents: lineExempt,
        vatableCents: lineTaxable,
        zeroRatedCents: lineZeroRated,
        vatCents: lineVat,
        netCents: lineNet + lineVat,
      ),
    );
  }
  return ScPwdBreakdown(
    subtotalCents: taxLines.fold<int>(0, (sum, line) => sum + line.grossCents),
    discountCents: discount,
    vatableSalesCents: taxable,
    vatExemptSalesCents: exempt,
    zeroRatedSalesCents: zeroRated,
    vatCents: vat,
    totalCents: total,
    accountantReviewRequired: regime == TaxRegime.percentageTax,
    lineBreakdowns: lineBreakdowns,
  );
}
