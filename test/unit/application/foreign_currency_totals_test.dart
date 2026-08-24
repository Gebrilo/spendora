import 'package:flutter_test/flutter_test.dart';

import 'package:spendora/application/services/budget/account_balance_sync.dart';
import 'package:spendora/application/services/budget/envelope_spend_sync.dart';
import 'package:spendora/application/services/insights/insights_service.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/entities/envelope.dart';
import 'package:spendora/domain/entities/transaction.dart';
import 'package:spendora/domain/enums/enums.dart';
import 'package:spendora/domain/repositories/account_repository.dart';
import 'package:spendora/domain/repositories/envelope_repository.dart';
import 'package:spendora/domain/repositories/transaction_repository.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';
import '../../test_utils/fake_budget_periods.dart';

/// What a foreign-currency transaction does to the figures derived from it.
///
/// Now that the CIB parser reads a USD charge as USD rather than mislabelling
/// some EGP figure from the same message, rows in a second currency reach every
/// total in the app - and all three of these sums were blind to currency. Two
/// added minor units straight across, so USD 60.00 counted as EGP 60.00; the
/// third used `Money.operator+`, which throws on a currency mismatch and would
/// have taken the Insights screen down.
///
/// The rule these pin: **a figure is derived only from the transactions already
/// in its own currency.** The app holds no exchange rate - see
/// `deriveUnallocatedMoney`, which skips foreign-currency accounts for the
/// same reason - so converting is not available, and guessing is worse than
/// abstaining. An excluded charge is corrected the moment the bank quotes a
/// balance that accounts for it.
void main() {
  const accountId = AccountId('acc-bank');
  const envelopeId = EnvelopeId('env-1');
  const periodId = BudgetPeriodId('period-1');
  final date = DateTime(2026, 8, 20);

  Account egpAccount({int openingMinor = 100000}) => Account(
        id: accountId,
        name: 'CIB',
        type: AccountType.bank,
        accountClass: AccountClass.asset,
        currentBalance: Money.egp(openingMinor),
        openingBalance: Money.egp(openingMinor),
        currency: Currency.egp,
        createdAt: DateTime(2026, 8, 1),
        updatedAt: DateTime(2026, 8, 1),
      );

  Transaction purchase(Money amount, {DateTime? on, Money? reportedBalance}) =>
      Transaction(
        id: TransactionId.generate(),
        accountId: accountId,
        envelopeId: envelopeId,
        transactionType: TransactionType.purchase,
        amount: amount,
        transactionDate: on ?? date,
        source: TransactionSource.androidSms,
        status: TransactionStatus.confirmed,
        reportedBalance: reportedBalance,
        createdAt: on ?? date,
        updatedAt: on ?? date,
      );

  group('deriveAccountBalance', () {
    test('leaves an EGP balance untouched by a USD charge', () {
      final balance = deriveAccountBalance(
        account: egpAccount(),
        transactions: [
          purchase(Money.fromMajor(60, Currency.usd)),
        ],
      );

      // Not 100000 - 6000: the sixty dollars are not sixty pounds.
      expect(balance, Money.egp(100000));
    });

    test('still applies the EGP charges alongside a USD one', () {
      final balance = deriveAccountBalance(
        account: egpAccount(),
        transactions: [
          purchase(Money.fromMajor(60, Currency.usd)),
          purchase(Money.egp(25000)),
        ],
      );

      expect(balance, Money.egp(75000));
    });

    test('does not anchor on a balance quoted in another currency', () {
      final balance = deriveAccountBalance(
        account: egpAccount(),
        transactions: [
          purchase(
            Money.fromMajor(60, Currency.usd),
            reportedBalance: Money.fromMajor(900, Currency.usd),
          ),
          purchase(Money.egp(25000), on: DateTime(2026, 8, 21)),
        ],
      );

      // Anchoring on USD 900.00 would have reported E£ 90,000.00 less the
      // later charge. The opening balance is the only EGP figure available.
      expect(balance, Money.egp(75000));
    });
  });

  group('EnvelopeSpendSync', () {
    test('does not count a USD purchase against an EGP envelope', () async {
      final envelopes = _StubEnvelopes(
        _envelope(id: envelopeId, periodId: periodId, allocatedMinor: 50000),
      );
      final sync = EnvelopeSpendSync(
        periodRepository: FakeBudgetPeriods.openEnded(),
        envelopeRepository: envelopes,
        transactionRepository: _StubTransactions([
          purchase(Money.fromMajor(60, Currency.usd)),
          purchase(Money.egp(10000)),
        ]),
        accountRepository: _StubAccounts([egpAccount()]),
      );

      await sync.sync(envelopeId);

      // Only the EGP purchase. Adding 6000 minor units for the dollars would
      // report E£ 160.00 spent against a bill of E£ 100.00 plus $60.00.
      expect(envelopes.written, Money.egp(10000));
    });
  });

  group('InsightsService', () {
    test('reports EGP totals without throwing on a USD row', () async {
      final service = InsightsService(
        transactionRepository: _StubTransactions([
          purchase(Money.fromMajor(60, Currency.usd)),
          purchase(Money.egp(10000)),
        ]),
        envelopeRepository: _StubEnvelopes(null),
        accountRepository: _StubAccounts([egpAccount()]),
      );

      final summary = await service.getSpendingSummary(
        startDate: DateTime(2026, 8, 1),
        endDate: DateTime(2026, 8, 31),
      );

      expect(summary.totalExpenses, Money.egp(10000));
    });

    test('leaves a USD row out of the per-envelope breakdown', () async {
      final envelope =
          _envelope(id: envelopeId, periodId: periodId, allocatedMinor: 50000);
      final service = InsightsService(
        transactionRepository: _StubTransactions([
          purchase(Money.fromMajor(60, Currency.usd)),
          purchase(Money.egp(10000)),
        ]),
        envelopeRepository: _StubEnvelopes(envelope),
        accountRepository: _StubAccounts([egpAccount()]),
      );

      final breakdown = await service.getEnvelopeBreakdown(
        startDate: DateTime(2026, 8, 1),
        endDate: DateTime(2026, 8, 31),
        periodId: periodId,
      );

      expect(
        breakdown.single.amountSpent,
        Money.egp(10000),
        reason: 'the USD purchase must not be counted, nor listed separately',
      );
    });
  });
}

Envelope _envelope({
  required EnvelopeId id,
  required BudgetPeriodId periodId,
  required int allocatedMinor,
}) {
  final now = DateTime(2026, 8, 1);
  return Envelope(
    id: id,
    name: 'Subscriptions',
    icon: 'shopping_cart',
    kind: EnvelopeKind.spending,
    budgetPeriodId: periodId,
    allocatedAmount: Money.egp(allocatedMinor),
    spentAmount: Money.zeroEgp,
    rolloverMode: RolloverMode.positiveOnly,
    rolloverAmount: Money.zeroEgp,
    createdAt: now,
    updatedAt: now,
  );
}

class _StubTransactions implements TransactionRepository {
  _StubTransactions(this._rows);

  final List<Transaction> _rows;

  @override
  Future<List<Transaction>> getByEnvelope(EnvelopeId id) async => _rows;

  @override
  Future<List<Transaction>> getByDateRange(DateTime start, DateTime end) async =>
      _rows;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}

class _StubEnvelopes implements EnvelopeRepository {
  _StubEnvelopes(this._envelope);

  Envelope? _envelope;

  /// The spend the sync last stored.
  Money? written;

  @override
  Future<Envelope?> getById(EnvelopeId id) async => _envelope;

  @override
  Future<List<Envelope>> getByBudgetPeriod(BudgetPeriodId id) async =>
      _envelope == null ? const [] : [_envelope!];

  @override
  Future<void> updateSpentAmount(EnvelopeId id, Money amount) async {
    written = amount;
    _envelope = _envelope?.copyWith(spentAmount: amount);
  }

  @override
  Future<int> getAlertLevel(EnvelopeId id) async => 0;

  @override
  Future<void> setAlertLevel(EnvelopeId id, int level) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}

/// Serves the accounts the opening-date rule is read from. None of them states
/// an opening date, so every row still counts and these tests stay about
/// currency and nothing else.
class _StubAccounts implements AccountRepository {
  _StubAccounts(this._accounts);

  final List<Account> _accounts;

  @override
  Future<List<Account>> getAll() async => _accounts;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}
