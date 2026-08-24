import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/enums/account_class.dart';
import 'package:spendora/domain/enums/account_type.dart';
import 'package:spendora/domain/value_objects/money.dart';

Account card({int balanceMinor = 0, int? limitMinor = 5000000}) {
  final base = Account.create(
    name: 'CIB Credit',
    type: AccountType.creditCard,
    creditLimit: limitMinor == null ? null : Money.egp(limitMinor),
  );
  return base.copyWith(currentBalance: Money.egp(balanceMinor));
}

void main() {
  group('a liability account', () {
    test('is what a credit card is created as', () {
      expect(card().accountClass, AccountClass.liability);
      expect(
        Account.create(name: 'CIB', type: AccountType.bank).accountClass,
        AccountClass.asset,
      );
    });

    test('reports a negative balance as debt owed', () {
      expect(card(balanceMinor: -100000).outstandingBalance, Money.egp(100000));
    });

    test('reports available credit as limit minus debt', () {
      expect(card(balanceMinor: -100000).availableCredit, Money.egp(4900000));
    });

    test('with no debt has its whole limit available', () {
      expect(card().outstandingBalance, Money.egp(0));
      expect(card().availableCredit, Money.egp(5000000));
    });

    test('overpaid reports no debt, not negative debt', () {
      // Paying more than is owed leaves a positive balance on the card. That
      // is credit in hand, not debt owed below zero.
      final overpaid = card(balanceMinor: 20000);
      expect(overpaid.outstandingBalance, Money.egp(0));
      expect(overpaid.availableCredit, Money.egp(5000000));
    });

    test('over its limit reports no headroom, not negative headroom', () {
      // Spending past the limit leaves nothing available. It does not leave
      // minus ten thousand available, which is not a quantity anybody can
      // borrow - and which, unclamped, was subtracted from a different card's
      // real headroom in `deriveNetPosition`.
      final over = card(balanceMinor: -6000000);
      expect(over.outstandingBalance, Money.egp(6000000));
      expect(over.availableCredit, Money.egp(0));
      expect(over.availableCredit!.isNegative, isFalse);
    });

    test('what the clamp discards is recovered from the limit and the debt',
        () {
      // Exactly at the limit and 10,000 past it report the same headroom, so
      // the overage has to be read off the two figures the user is shown.
      // That comparison is what the credit panel renders as "Over limit by".
      final atLimit = card(balanceMinor: -5000000);
      final over = card(balanceMinor: -6000000);
      expect(atLimit.availableCredit, Money.egp(0));
      expect(over.availableCredit, Money.egp(0));

      expect(atLimit.outstandingBalance! > atLimit.creditLimit!, isFalse);
      expect(over.outstandingBalance! > over.creditLimit!, isTrue);
      expect(over.outstandingBalance! - over.creditLimit!, Money.egp(1000000));
    });

    test('hides available credit when the limit is unknown', () {
      // NULL limit means "not told yet". Guessing would show a wrong number
      // on the user's card screen; null lets the UI omit the row.
      expect(card(balanceMinor: -100000, limitMinor: null).availableCredit,
          isNull);
    });
  });

  group('an asset account', () {
    test('has no debt and no available credit', () {
      final bank = Account.create(name: 'CIB', type: AccountType.bank)
          .copyWith(currentBalance: Money.egp(-5000));
      expect(bank.outstandingBalance, isNull);
      expect(bank.availableCredit, isNull);
    });
  });
}
