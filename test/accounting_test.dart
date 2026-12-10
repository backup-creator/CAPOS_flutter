import 'dart:convert';

import 'package:ca_pos_mobile/core/accounting/accounting.dart';
import 'package:ca_pos_mobile/core/models/offline_sale.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('cash and dual-ledger golden cases', () {
    test('cash change credits only applied cash using stable payment ID', () {
      final payments = allocatePayments(
        saleId: '101',
        totalCents: centsFromPesos(251),
        payments: [
          PaymentInput(
            id: 'p1',
            method: TenderMethod.cash,
            tenderedCents: centsFromPesos(300),
          ),
        ],
      );
      final ledger = DrawerLedger();

      expect(payments.single.changeGivenCents, centsFromPesos(49));
      final movement = saleCashMovements(
        saleId: '101',
        shiftId: '10',
        payments: payments,
      ).single;
      expect(movement.amountCents, centsFromPesos(251));
      expect(movement.eventKey, 'sale:101:payment:p1:cash_in');
      expect(ledger.add(movement), isTrue);
      expect(ledger.balance('10'), centsFromPesos(251));
    });

    test('mixed and multiple cash tenders stay separate from e-wallet', () {
      final exactSplit = allocatePayments(
        saleId: 'split-1',
        totalCents: centsFromPesos(850),
        payments: [
          PaymentInput(
            id: 'wallet-1',
            method: TenderMethod.gcash,
            tenderedCents: centsFromPesos(500),
          ),
          PaymentInput(
            id: 'cash-1',
            method: TenderMethod.cash,
            tenderedCents: centsFromPesos(400),
          ),
        ],
      );
      expect(exactSplit.last.changeGivenCents, centsFromPesos(50));
      expect(exactSplit.last.appliedCents, centsFromPesos(350));

      final payments = allocatePayments(
        saleId: '102',
        totalCents: centsFromPesos(850),
        payments: [
          PaymentInput(
            id: 'p1',
            method: TenderMethod.gcash,
            tenderedCents: centsFromPesos(500),
          ),
          PaymentInput(
            id: 'p2',
            method: TenderMethod.cash,
            tenderedCents: centsFromPesos(200),
          ),
          PaymentInput(
            id: 'p3',
            method: TenderMethod.cash,
            tenderedCents: centsFromPesos(200),
          ),
        ],
      );
      final cashMovements = saleCashMovements(
        saleId: '102',
        shiftId: '10',
        payments: payments,
      );
      final ledger = DrawerLedger();

      expect(payments.last.changeGivenCents, centsFromPesos(50));
      expect(
        payments
            .where((payment) => payment.method == TenderMethod.gcash)
            .fold(0, (total, payment) => total + payment.appliedCents),
        centsFromPesos(500),
      );
      expect(cashMovements.map((movement) => movement.eventKey).toSet(), {
        'sale:102:payment:p2:cash_in',
        'sale:102:payment:p3:cash_in',
      });
      expect(
        cashMovements.fold(0, (sum, movement) => sum + movement.amountCents),
        centsFromPesos(350),
      );
      expect(ledger.add(cashMovements.first), isTrue);
      expect(ledger.add(cashMovements.last), isTrue);
      expect(ledger.add(cashMovements.last), isFalse);
      expect(ledger.balance('10'), centsFromPesos(350));
    });

    test('void removes net sales but records the cash return once', () {
      final payments = allocatePayments(
        saleId: '101',
        totalCents: centsFromPesos(251),
        payments: [
          PaymentInput(
            id: 'p1',
            method: TenderMethod.cash,
            tenderedCents: centsFromPesos(300),
          ),
        ],
      );
      final ledger = DrawerLedger();
      ledger.add(
        saleCashMovements(
          saleId: '101',
          shiftId: '10',
          payments: payments,
        ).single,
      );
      final voidMovement = voidCashMovements(
        saleId: '101',
        shiftId: '10',
        payments: payments,
      ).single;
      expect(ledger.add(voidMovement), isTrue);
      expect(ledger.add(voidMovement), isFalse);
      expect(ledger.balance('10'), 0);
      expect(
        netSalesCents([
          SaleRecord(
            id: '101',
            shiftId: '10',
            status: SaleStatus.voided,
            netAmountCents: centsFromPesos(251),
          ),
        ]),
        0,
      );

      final authorization = AuthorizationRecord.fromVerifiedUser(
        user: const VerifiedUser(id: 'manager-7', role: 'manager'),
        reason: 'Customer cancellation',
        authorizedAt: DateTime.utc(2026, 12, 10),
      );
      expect(authorization.toJson(), {
        'authorized_by_user_id': 'manager-7',
        'authorized_by_role': 'manager',
        'reason': 'Customer cancellation',
        'authorized_at': '2026-12-10T00:00:00.000Z',
      });
      expect(jsonEncode(authorization.toJson()), isNot(contains('pin')));
    });
  });

  group('shift and refund golden cases', () {
    test(
      'void requires a matching open shift and a non-null shift binding',
      () {
        expect(
          canVoidSale(
            saleShiftId: '10',
            currentShiftId: '10',
            originalShiftStatus: ShiftStatus.open,
          ),
          isTrue,
        );
        expect(
          canVoidSale(
            saleShiftId: '10',
            currentShiftId: '11',
            originalShiftStatus: ShiftStatus.closed,
          ),
          isFalse,
        );
        expect(
          canVoidSale(
            saleShiftId: null,
            currentShiftId: '11',
            originalShiftStatus: ShiftStatus.open,
          ),
          isFalse,
        );
      },
    );

    test('opening float and closed shift Z snapshot are immutable', () {
      final ledger = DrawerLedger();
      expect(ledger.addOpeningFloat('11', centsFromPesos(500)), isTrue);
      expect(ledger.addOpeningFloat('11', centsFromPesos(500)), isFalse);
      ledger.add(
        const DrawerMovement(
          eventKey: 'seed:cash',
          shiftId: '10',
          type: DrawerMovementType.saleCashIn,
          amountCents: 100000,
        ),
      );
      expect(ledger.closeShift('10'), 100000);
      expect(ledger.closeShift('10'), 100000);
      expect(ledger.zSnapshot('10'), 100000);
      expect(
        () => ledger.add(
          const DrawerMovement(
            eventKey: 'late:cash',
            shiftId: '10',
            type: DrawerMovementType.refundCashOut,
            amountCents: -100,
          ),
        ),
        throwsStateError,
      );
      expect(ledger.balance('11'), centsFromPesos(500));
    });

    test(
      'partial refunds cap quantities and post confirmed settlement once',
      () {
        final drawer = DrawerLedger()
          ..add(
            const DrawerMovement(
              eventKey: 'old-shift:sales',
              shiftId: '10',
              type: DrawerMovementType.saleCashIn,
              amountCents: 100000,
            ),
          )
          ..closeShift('10')
          ..addOpeningFloat('11', centsFromPesos(500));
        final refunds = RefundBook(
          originalLines: {
            'line-1': RefundLine(
              lineId: 'line-1',
              quantity: 2,
              amountCents: centsFromPesos(251),
            ),
          },
          drawer: drawer,
        );
        refunds.create(
          RefundRequest(
            id: 'r1',
            settlementId: 's1',
            shiftId: '11',
            lineId: 'line-1',
            quantity: 1,
            amountCents: centsFromPesos(125.50),
            method: TenderMethod.cash,
            status: SettlementStatus.confirmed,
            stockDisposition: StockDisposition.restock,
          ),
        );
        expect(drawer.balance('11'), centsFromPesos(374.50));
        refunds.create(
          RefundRequest(
            id: 'r2',
            settlementId: 's2',
            shiftId: '11',
            lineId: 'line-1',
            quantity: 1,
            amountCents: centsFromPesos(125.50),
            method: TenderMethod.cash,
            status: SettlementStatus.pending,
            stockDisposition: StockDisposition.damaged,
          ),
        );
        expect(drawer.balance('11'), centsFromPesos(374.50));
        expect(refunds.confirm('r2'), isTrue);
        expect(refunds.confirm('r2'), isFalse);
        expect(drawer.balance('11'), centsFromPesos(249));
        expect(drawer.zSnapshot('10'), 100000);
        expect(
          drawer.movements.where(
            (movement) =>
                movement.eventKey == 'refund:r2:settlement:s2:cash_out',
          ),
          hasLength(1),
        );
        expect(
          () => refunds.create(
            RefundRequest(
              id: 'r3',
              settlementId: 's3',
              shiftId: '11',
              lineId: 'line-1',
              quantity: 1,
              amountCents: centsFromPesos(1),
              method: TenderMethod.cash,
              status: SettlementStatus.confirmed,
              stockDisposition: StockDisposition.restock,
            ),
          ),
          throwsStateError,
        );
      },
    );

    test('confirmed e-wallet refund never changes physical drawer cash', () {
      final drawer = DrawerLedger()..addOpeningFloat('11', centsFromPesos(500));
      final refunds = RefundBook(
        originalLines: {
          'line-1': RefundLine(
            lineId: 'line-1',
            quantity: 1,
            amountCents: centsFromPesos(125.50),
          ),
        },
        drawer: drawer,
      );
      refunds.create(
        RefundRequest(
          id: 'r-gcash',
          settlementId: 's-gcash',
          shiftId: '11',
          lineId: 'line-1',
          quantity: 1,
          amountCents: centsFromPesos(125.50),
          method: TenderMethod.gcash,
          status: SettlementStatus.confirmed,
          stockDisposition: StockDisposition.restock,
        ),
      );
      expect(drawer.balance('11'), centsFromPesos(500));
      expect(refunds.tenderSettlements.single.method, TenderMethod.gcash);
      expect(
        refunds.tenderSettlements.single.amountCents,
        -centsFromPesos(125.50),
      );
    });
  });

  group('tax and discount golden cases', () {
    test('SC/PWD discount applies only to eligible items in each regime', () {
      final lines = [
        const TaxLine(lineIndex: 0, grossCents: 11200, scPwdEligible: true),
        const TaxLine(lineIndex: 1, grossCents: 5600, scPwdEligible: false),
      ];
      final nonVat = calculateScPwd(regime: TaxRegime.nonVat, lines: lines);
      expect(nonVat.discountCents, 2240);
      expect(nonVat.totalCents, 14560);
      expect(nonVat.vatCents, 0);

      final percentageTax = calculateScPwd(
        regime: TaxRegime.percentageTax,
        lines: lines,
      );
      expect(percentageTax.totalCents, 14560);
      expect(percentageTax.vatCents, 0);
      expect(percentageTax.accountantReviewRequired, isTrue);

      final vat = calculateScPwd(regime: TaxRegime.vatRegistered, lines: lines);
      expect(vat.discountCents, 2000);
      expect(vat.vatCents, 600);
      expect(vat.totalCents, 13600);
    });

    test('largest remainder allocation ties break by receipt line order', () {
      final allocations = allocateDiscountLargestRemainder(
        discountCents: centsFromPesos(10),
        lines: const [
          DiscountLine(lineIndex: 2, amountCents: 10000),
          DiscountLine(lineIndex: 1, amountCents: 10000),
          DiscountLine(lineIndex: 3, amountCents: 10000),
        ],
      );
      expect(allocations, {1: 334, 2: 333, 3: 333});
      expect(allocations.values.fold(0, (sum, value) => sum + value), 1000);
    });
  });

  test('sale JSON encoding strips PIN fields recursively', () {
    final serialized = const OfflineSale('101', {
      'status': 'voided',
      'manager_pin': '123456',
      'payments': [
        {'method': 'cash', 'amount': 251, 'pin': '654321'},
      ],
      'audit': {'ownerPin': '1111', 'authorized_by_user_id': 7},
    }).encode();
    final decoded = jsonDecode(serialized) as Map<String, dynamic>;
    final payment = (decoded['payments'] as List).single as Map;
    final audit = decoded['audit'] as Map;

    expect(decoded, isNot(contains('manager_pin')));
    expect(payment, isNot(contains('pin')));
    expect(audit, isNot(contains('ownerPin')));
    expect(audit['authorized_by_user_id'], 7);
    expect(serialized, isNot(contains('123456')));
    expect(serialized, isNot(contains('654321')));
    expect(serialized, isNot(contains('1111')));
  });
}
