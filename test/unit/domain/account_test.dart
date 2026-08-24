import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/enums/account_class.dart';
import 'package:spendora/domain/enums/account_type.dart';
import 'package:spendora/domain/enums/currency.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';

void main() {
  group('re-typing an account through copyWith', () {
    test('re-typing a bank account as a card makes it a liability', () {
      // `AccountActions.update` edits the type and nothing else, so without
      // this the edit screen produced `type: creditCard, accountClass: asset`
      // - a card that still eats the cash pool.
      final bank = Account.create(name: 'CIB', type: AccountType.bank);
      final card = bank.copyWith(type: AccountType.creditCard);
      expect(card.accountClass, AccountClass.liability);
    });

    test('re-typing a card as a bank account makes it an asset again', () {
      final card = Account.create(name: 'CIB', type: AccountType.creditCard);
      expect(card.copyWith(type: AccountType.bank).accountClass,
          AccountClass.asset);
    });

    test('re-typing leaves a class the user deliberately chose alone', () {
      // A bank account filed as a liability is somebody tracking a loan. The
      // type changing is no reason to overrule them.
      final loan = Account.create(
        name: 'Car loan',
        type: AccountType.bank,
        accountClass: AccountClass.liability,
      );
      expect(loan.copyWith(type: AccountType.cash).accountClass,
          AccountClass.liability);
    });

    test('a class passed alongside a type wins over both', () {
      final bank = Account.create(name: 'CIB', type: AccountType.bank);
      final odd = bank.copyWith(
        type: AccountType.creditCard,
        accountClass: AccountClass.asset,
      );
      expect(odd.accountClass, AccountClass.asset);
    });

    test('a copy that does not re-type never touches the class', () {
      final card = Account.create(name: 'CIB', type: AccountType.creditCard);
      expect(card.copyWith(name: 'CIB Platinum').accountClass,
          AccountClass.liability);
    });
  });

  group('the date an opening balance describes', () {
    test('a typed opening balance is dated the day it was typed', () {
      // Otherwise the date reads "beginning of time" and a backfill scan
      // applies transactions the typed figure already includes, double-
      // counting them against the balance the user just entered.
      final account = Account.create(
        name: 'CIB',
        type: AccountType.bank,
        initialBalance: Money.egp(1250000),
      );
      expect(account.openingBalanceDate, account.createdAt);
    });

    test('no opening balance leaves the date open', () {
      // Nothing was stated about today, so nothing may be excluded: a user
      // who skipped the field may be about to import their whole history,
      // and dating it would strand every transaction before now.
      final account = Account.create(name: 'CIB', type: AccountType.bank);
      expect(account.openingBalanceDate, isNull);
    });

    test('an explicitly passed date wins over both', () {
      final account = Account.create(
        name: 'CIB',
        type: AccountType.bank,
        initialBalance: Money.egp(1250000),
        openingBalanceDate: DateTime(2026, 1, 1),
      );
      expect(account.openingBalanceDate, DateTime(2026, 1, 1));
    });
  });

  group('account equality', () {
    // Accounts travel through repository streams and Riverpod providers that
    // drop a value equal to the one before it. A field missing from `props`
    // is therefore not untidiness: a reclassified card would compare equal to
    // its old self and never reach the screen.
    final at = DateTime(2026, 8, 24);
    Account account({
      AccountClass accountClass = AccountClass.asset,
      Money? creditLimit,
      DateTime? openingBalanceDate,
    }) =>
        Account(
          id: const AccountId('acc-1'),
          name: 'CIB',
          type: AccountType.bank,
          currentBalance: Money.egp(100000),
          accountClass: accountClass,
          creditLimit: creditLimit,
          openingBalance: Money.egp(100000),
          openingBalanceDate: openingBalanceDate,
          currency: Currency.egp,
          createdAt: at,
          updatedAt: at,
        );

    test('an unchanged copy equals the original', () {
      // `updatedAt` is passed back because `copyWith` stamps it with the
      // current time otherwise - that is its job, not a difference in state.
      expect(account().copyWith(updatedAt: at), account());
    });

    test('a different class is a different account', () {
      expect(account(accountClass: AccountClass.liability), isNot(account()));
    });

    test('a different credit limit is a different account', () {
      expect(account(creditLimit: Money.egp(5000000)), isNot(account()));
    });

    test('a different opening date is a different account', () {
      expect(account(openingBalanceDate: at), isNot(account()));
    });
  });

  group('a credit limit in the wrong currency', () {
    // `credit_limit_minor` is a currency-less INTEGER column: the limit is
    // rebuilt in the account's currency on the way back out. A mismatch in
    // memory is therefore not a throw waiting to happen but a figure that
    // silently changes denomination, so it is refused at construction.
    test('is refused when the account is created', () {
      expect(
        () => Account.create(
          name: 'CIB Credit',
          type: AccountType.creditCard,
          currency: Currency.usd,
          creditLimit: Money.egp(5000000),
        ),
        throwsA(isA<AssertionError>()),
      );
    });

    test('is refused when the account changes currency', () {
      final card = Account.create(
        name: 'CIB Credit',
        type: AccountType.creditCard,
        creditLimit: Money.egp(5000000),
      );
      expect(
        () => card.copyWith(currency: Currency.usd),
        throwsA(isA<AssertionError>()),
      );
    });

    test('is refused when the limit changes currency', () {
      final card = Account.create(
        name: 'CIB Credit',
        type: AccountType.creditCard,
        creditLimit: Money.egp(5000000),
      );
      expect(
        () => card.copyWith(creditLimit: Money.fromMinor(500, Currency.usd)),
        throwsA(isA<AssertionError>()),
      );
    });
  });
}
