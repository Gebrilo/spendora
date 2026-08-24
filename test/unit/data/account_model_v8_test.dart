import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/data/models/account_model.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/enums/account_class.dart';
import 'package:spendora/domain/enums/account_type.dart';
import 'package:spendora/domain/value_objects/money.dart';

/// A row as it existed before v8: the three new columns are simply absent.
Map<String, dynamic> preV8Row({String type = 'bank'}) => {
      'id': 'a',
      'name': 'CIB',
      'type': type,
      'currency': 'EGP',
      'current_balance_minor': 100,
      'opening_balance_minor': 100,
      'is_active': 1,
      'display_order': 0,
      'created_at': '2026-01-01T00:00:00.000',
      'updated_at': '2026-01-01T00:00:00.000',
    };

void main() {
  group('the v8 columns at the persistence boundary', () {
    test('a row written before v8 reads back as an asset with no limit', () {
      final account = AccountModel.fromMap(preV8Row()).toEntity();
      expect(account.accountClass, AccountClass.asset);
      expect(account.creditLimit, isNull);
      expect(account.openingBalanceDate, isNull);
    });

    test('a credit card row written before v8 reads back as a liability', () {
      // The whole point of composing the fallback with `defaultFor`: an
      // install that upgraded without running the backfill - or a row the
      // backfill missed - must not read its card back as a pool of cash.
      final account =
          AccountModel.fromMap(preV8Row(type: 'creditCard')).toEntity();
      expect(account.accountClass, AccountClass.liability);
    });

    test('a stored class wins over the default for the type', () {
      // The class is settable independently of the type. A user who filed a
      // bank account as a liability meant it, and reading must not overwrite
      // that with `defaultFor(bank)`.
      final row = preV8Row()..['account_class'] = 'liability';
      expect(AccountModel.fromMap(row).toEntity().accountClass,
          AccountClass.liability);
    });

    test('an unreadable class falls back to the default for the type', () {
      final row = preV8Row(type: 'creditCard')..['account_class'] = 'wat';
      expect(AccountModel.fromMap(row).toEntity().accountClass,
          AccountClass.liability);
    });

    test('a credit card round-trips its class, limit and opening date', () {
      final original = Account.create(
        name: 'CIB Credit',
        type: AccountType.creditCard,
        creditLimit: Money.egp(5000000),
        openingBalanceDate: DateTime(2026, 8, 24),
        initialBalance: Money.egp(-2500000),
      );
      final restored =
          AccountModel.fromMap(AccountModel.fromEntity(original).toMap())
              .toEntity();
      expect(restored.accountClass, AccountClass.liability);
      expect(restored.creditLimit, Money.egp(5000000));
      expect(restored.openingBalanceDate, DateTime(2026, 8, 24));
      expect(restored.outstandingBalance, Money.egp(2500000));
      expect(restored.availableCredit, Money.egp(2500000));
    });

    test('an asset account writes nulls into the three nullable columns', () {
      final map = AccountModel.fromEntity(
        Account.create(name: 'CIB', type: AccountType.bank),
      ).toMap();
      expect(map['account_class'], 'asset');
      expect(map['credit_limit_minor'], isNull);
      expect(map['opening_balance_date'], isNull);
    });
  });
}
