import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/entities/envelope.dart';
import 'package:spendora/domain/entities/transaction.dart';
import 'package:spendora/domain/enums/account_class.dart';
import 'package:spendora/domain/enums/account_type.dart';
import 'package:spendora/domain/enums/currency.dart';
import 'package:spendora/domain/enums/envelope_kind.dart';
import 'package:spendora/domain/enums/rollover_mode.dart';
import 'package:spendora/domain/enums/transaction_source.dart';
import 'package:spendora/domain/enums/transaction_status.dart';
import 'package:spendora/domain/enums/transaction_type.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';

/// Wraps a widget with MaterialApp and ProviderScope for testing.
Widget wrapWithApp(Widget child, {List<Override>? overrides}) {
  return ProviderScope(
    overrides: overrides ?? [],
    child: MaterialApp(
      home: Scaffold(body: child),
    ),
  );
}

/// Creates a MaterialApp with theme for testing.
Widget wrapWithMaterial(Widget child) {
  return MaterialApp(
    theme: ThemeData.light(useMaterial3: true),
    home: Scaffold(body: child),
  );
}

/// Test data factories.
class TestData {
  /// Creates a test Money instance.
  static Money money({
    int amount = 10000,
    Currency currency = Currency.egp,
  }) {
    return Money.fromMinorUnits(amount, currency);
  }

  /// Creates a test Account instance.
  static Account account({
    String? id,
    String name = 'Test Account',
    AccountType type = AccountType.bank,
    Currency currency = Currency.egp,
    int balance = 100000,
    String? lastFourDigits,
    String? bankName,
  }) {
    return Account(
      id: AccountId(id ?? 'test-account-${DateTime.now().millisecondsSinceEpoch}'),
      name: name,
      type: type,
      accountClass: AccountClass.defaultFor(type),
      currency: currency,
      currentBalance: Money.fromMinorUnits(balance, currency),
      openingBalance: Money.fromMinorUnits(balance, currency),
      maskedCardDigits: lastFourDigits,
      institution: bankName,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
  }

  /// Creates a test Envelope instance.
  static Envelope envelope({
    String? id,
    String name = 'Test Envelope',
    String? periodId,
    int allocated = 50000,
    int spent = 25000,
    String icon = 'shopping_cart',
    RolloverMode rolloverMode = RolloverMode.none,
    Currency currency = Currency.egp,
    EnvelopeKind kind = EnvelopeKind.spending,
    int? target,
  }) {
    return Envelope(
      id: EnvelopeId(id ?? 'test-envelope-${DateTime.now().millisecondsSinceEpoch}'),
      name: name,
      kind: kind,
      targetAmount:
          target == null ? null : Money.fromMinorUnits(target, currency),
      budgetPeriodId: BudgetPeriodId(periodId ?? 'test-period'),
      allocatedAmount: Money.fromMinorUnits(allocated, currency),
      spentAmount: Money.fromMinorUnits(spent, currency),
      icon: icon,
      rolloverMode: rolloverMode,
      rolloverAmount: Money.zero(currency),
      displayOrder: 0,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
  }

  /// Creates a test Transaction instance.
  static Transaction transaction({
    String? id,
    String? accountId,
    String? envelopeId,
    int amount = 5000,
    TransactionType type = TransactionType.purchase,
    String? merchant,
    String? description,
    DateTime? transactedAt,
    TransactionSource source = TransactionSource.manual,
    TransactionStatus status = TransactionStatus.confirmed,
    Currency currency = Currency.egp,
  }) {
    return Transaction(
      id: TransactionId(id ?? 'test-tx-${DateTime.now().millisecondsSinceEpoch}'),
      accountId: AccountId(accountId ?? 'test-account'),
      envelopeId: envelopeId != null ? EnvelopeId(envelopeId) : null,
      transactionType: type,
      amount: Money.fromMinorUnits(amount, currency),
      merchantRaw: merchant ?? 'Test Merchant',
      // merchantNormalized holds the canonical *display* name (see
      // MerchantNormalizer.normalize and Transaction.displayMerchant, which
      // renders this field). Lowercasing it here made every tile show
      // "carrefour" instead of "Carrefour".
      merchantNormalized: merchant,
      transactionDate: transactedAt ?? DateTime.now(),
      source: source,
      status: status,
      notes: description,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
  }

  /// Creates a purchase transaction.
  static Transaction purchase({
    int amount = 5000,
    String merchant = 'Test Store',
    DateTime? date,
  }) {
    return transaction(
      // Stored unsigned: direction comes from the type, and
      // Transaction.signedAmount applies the sign.
      amount: amount.abs(),
      type: TransactionType.purchase,
      merchant: merchant,
      transactedAt: date,
    );
  }

  /// Creates an income transaction.
  static Transaction income({
    int amount = 50000,
    String? description,
    DateTime? date,
  }) {
    return transaction(
      amount: amount.abs(),
      type: TransactionType.income,
      description: description ?? 'Salary',
      transactedAt: date,
    );
  }

  /// Creates an ATM withdrawal transaction.
  static Transaction atmWithdrawal({
    int amount = 10000,
    DateTime? date,
  }) {
    return transaction(
      amount: amount.abs(),
      type: TransactionType.atmWithdrawal,
      merchant: 'ATM',
      transactedAt: date,
    );
  }

  /// Creates a list of sample transactions.
  static List<Transaction> sampleTransactions() {
    return [
      purchase(amount: 5000, merchant: 'Carrefour'),
      purchase(amount: 3000, merchant: 'Shell'),
      income(amount: 50000, description: 'Salary'),
      atmWithdrawal(amount: 10000),
      purchase(amount: 2500, merchant: 'Pizza Hut'),
    ];
  }

  /// Creates a list of sample envelopes.
  static List<Envelope> sampleEnvelopes() {
    return [
      envelope(name: 'Groceries', allocated: 30000, spent: 15000, icon: 'shopping_cart'),
      envelope(name: 'Fuel', allocated: 20000, spent: 12000, icon: 'local_gas_station'),
      envelope(name: 'Dining', allocated: 15000, spent: 10000, icon: 'restaurant'),
      envelope(name: 'Entertainment', allocated: 10000, spent: 5000, icon: 'movie'),
    ];
  }
}

/// Matcher for Money values.
Matcher equalsMoney(Money expected) {
  return predicate<Money>(
    (actual) =>
        actual.minorUnits == expected.minorUnits &&
        actual.currency == expected.currency,
    'equals ${expected.format()}',
  );
}

/// Matcher for positive Money values.
Matcher isPositiveMoney() {
  return predicate<Money>(
    (actual) => actual.isPositive,
    'is positive Money',
  );
}

/// Matcher for negative Money values.
Matcher isNegativeMoney() {
  return predicate<Money>(
    (actual) => actual.isNegative,
    'is negative Money',
  );
}

/// Matcher for zero Money values.
Matcher isZeroMoney() {
  return predicate<Money>(
    (actual) => actual.isZero,
    'is zero Money',
  );
}
