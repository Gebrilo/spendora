import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/data/models/transaction_model.dart';
import 'package:spendora/domain/entities/transaction.dart';
import 'package:spendora/domain/enums/currency.dart';
import 'package:spendora/domain/enums/transaction_source.dart';
import 'package:spendora/domain/enums/transaction_status.dart';
import 'package:spendora/domain/enums/transaction_type.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';

/// The reported balance across the entity <-> row boundary.
///
/// This boundary is where the field was lost before it existed: `TransactionModel`
/// copies every column by hand in four separate places (`fromMap`, `toMap`,
/// `fromEntity`, `toEntity`), so a field added to the entity and forgotten in
/// any one of them compiles, runs, and silently stores nothing. The ingestion
/// test proves the entity carries the figure; only a round trip proves the
/// database would.
void main() {
  Transaction transaction({Money? reportedBalance}) {
    final at = DateTime(2026, 8, 19, 10);
    return Transaction(
      id: const TransactionId('tx-1'),
      accountId: const AccountId('acc-1'),
      transactionType: TransactionType.purchase,
      amount: Money.egp(25000),
      merchantRaw: 'TALABAT',
      transactionDate: at,
      source: TransactionSource.androidSms,
      status: TransactionStatus.confirmed,
      reportedBalance: reportedBalance,
      createdAt: at,
      updatedAt: at,
    );
  }

  group('TransactionModel reported balance', () {
    test('survives a full entity -> row -> entity round trip', () {
      final original = transaction(reportedBalance: Money.egp(450000));

      final row = TransactionModel.fromEntity(original).toMap();
      final restored = TransactionModel.fromMap(row).toEntity();

      expect(restored.reportedBalance, Money.egp(450000));
    });

    test('reaches the row under the column name the schema declares', () {
      final row = TransactionModel.fromEntity(
        transaction(reportedBalance: Money.egp(450000)),
      ).toMap();

      // The literal name matters: the migration and the CREATE TABLE both
      // spell it this way, and a mismatch here would be an SQLite error on
      // insert rather than a test failure.
      expect(row['reported_balance_minor'], 450000);
    });

    test('stays null when the message stated no balance', () {
      final row = TransactionModel.fromEntity(transaction()).toMap();

      // Not zero. Zero would read back as an empty account, which is what a
      // credit-card charge - reporting a limit rather than a balance - would
      // otherwise claim about the card.
      expect(row['reported_balance_minor'], isNull);
      expect(TransactionModel.fromMap(row).toEntity().reportedBalance, isNull);
    });

    test('a pre-v4 row with no such column reads back as null', () {
      final row = TransactionModel.fromEntity(
        transaction(reportedBalance: Money.egp(450000)),
      ).toMap()
        ..remove('reported_balance_minor');

      // Every row written before the v4 migration is exactly this shape.
      expect(TransactionModel.fromMap(row).toEntity().reportedBalance, isNull);
    });

    test('is denominated in the row currency, not a default', () {
      final row = TransactionModel.fromEntity(
        transaction(reportedBalance: Money.egp(450000)),
      ).toMap()
        ..['currency'] = Currency.usd.code;

      final restored = TransactionModel.fromMap(row).toEntity();
      expect(restored.reportedBalance?.currency, Currency.usd);
    });
  });
}
