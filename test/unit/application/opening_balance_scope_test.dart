import 'package:flutter_test/flutter_test.dart';

import 'package:spendora/application/services/budget/account_balance_sync.dart';
import 'package:spendora/application/services/budget/envelope_spend_sync.dart';
import 'package:spendora/application/services/budget/unallocated_money.dart';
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

/// What an account's opening-balance date does to the figures that are *not*
/// its balance.
///
/// **The user this is about.** They add their bank account, read the balance
/// off their banking app, type it in, and let the background sweep read ninety
/// days of SMS. `deriveAccountBalance` already knows that a purchase from six
/// weeks ago is inside the figure they just typed and refuses to subtract it
/// twice. Nothing else did. So their balance was right while their envelopes
/// were spent down by that same six weeks of purchases, and the Insights screen
/// reported a month of spending they had already accounted for.
///
/// **Why understating was not good enough.** `deriveUnallocatedMoney` is
/// `accounts − envelopes`. Moving one side and not the other moves the pool by
/// exactly the rows the two sides disagree about, and
/// `BudgetCycleService._closeCycle` banks that pool as real money at the end of
/// a cycle. The last group here is the one that matters most: the pool must
/// come out the same whether or not the pre-opening rows exist, because both
/// sides dropped them together.
///
/// **What stays exactly as it was.** A null [Account.openingBalanceDate] means
/// "beginning of time" - which is what every account migrated into v8 carries,
/// having never stated a date - and applies everything. A row dated *exactly
/// on* the opening date is applied too: the date is the instant the figure was
/// stated, not a day after it.
void main() {
  const bankId = AccountId('acc-bank');
  const cardId = AccountId('acc-second');
  const groceriesId = EnvelopeId('env-groceries');
  const fuelId = EnvelopeId('env-fuel');
  const periodId = BudgetPeriodId('period-1');

  /// The moment the user typed their balance in.
  final openedOn = DateTime(2026, 8, 24, 14, 30);
  final beforeOpening = DateTime(2026, 8, 1);
  final afterOpening = DateTime(2026, 8, 25);

  Account account({
    AccountId id = bankId,
    int openingMinor = 1000000,
    DateTime? openingDate,
  }) {
    return Account(
      id: id,
      name: id.value,
      type: AccountType.bank,
      accountClass: AccountClass.asset,
      currentBalance: Money.egp(openingMinor),
      openingBalance: Money.egp(openingMinor),
      openingBalanceDate: openingDate,
      currency: Currency.egp,
      createdAt: DateTime(2026, 7, 1),
      updatedAt: DateTime(2026, 7, 1),
    );
  }

  Envelope envelope({
    EnvelopeId id = groceriesId,
    int allocatedMinor = 300000,
  }) {
    return Envelope(
      id: id,
      name: id.value,
      icon: 'shopping_cart',
      budgetPeriodId: periodId,
      allocatedAmount: Money.egp(allocatedMinor),
      spentAmount: Money.zeroEgp,
      rolloverMode: RolloverMode.positiveOnly,
      rolloverAmount: Money.zeroEgp,
      createdAt: DateTime(2026, 8, 1),
      updatedAt: DateTime(2026, 8, 1),
    );
  }

  Transaction purchase({
    required int minor,
    required DateTime on,
    AccountId accountId = bankId,
    EnvelopeId? envelopeId = groceriesId,
  }) {
    return Transaction(
      id: TransactionId.generate(),
      accountId: accountId,
      envelopeId: envelopeId,
      transactionType: TransactionType.purchase,
      amount: Money.egp(minor),
      transactionDate: on,
      source: TransactionSource.androidSms,
      status: TransactionStatus.confirmed,
      createdAt: on,
      updatedAt: on,
    );
  }

  EnvelopeSpendSync spendSync(
    _FakeAccounts accounts,
    _FakeTransactions rows,
    _FakeEnvelopes envelopes,
  ) {
    return EnvelopeSpendSync(
      periodRepository: FakeBudgetPeriods.openEnded(),
      envelopeRepository: envelopes,
      transactionRepository: rows,
      accountRepository: accounts,
    );
  }

  InsightsService insights(_FakeAccounts accounts, _FakeTransactions rows) {
    return InsightsService(
      transactionRepository: rows,
      envelopeRepository: _FakeEnvelopes(const []),
      accountRepository: accounts,
    );
  }

  Future<SpendingSummary> summarise(
    _FakeAccounts accounts,
    _FakeTransactions rows,
  ) {
    return insights(accounts, rows).getSpendingSummary(
      startDate: DateTime(2026, 7, 1),
      endDate: DateTime(2026, 9, 1),
    );
  }

  group('EnvelopeSpendSync and the opening balance date', () {
    test('a purchase from before the opening date is not spent again',
        () async {
      final accounts = _FakeAccounts([account(openingDate: openedOn)]);
      final envelopes = _FakeEnvelopes([envelope()]);
      final rows = _FakeTransactions([
        purchase(minor: 50000, on: beforeOpening),
        purchase(minor: 20000, on: afterOpening),
      ]);

      await spendSync(accounts, rows, envelopes).sync(groceriesId);

      // E£200.00, not E£700.00. The E£500.00 charge is already inside the
      // balance the user typed on the 24th; spending it out of the envelope as
      // well is the same money twice.
      expect(envelopes.spentOf(groceriesId), Money.egp(20000));
    });

    test('a purchase dated exactly on the opening date is still spent',
        () async {
      final accounts = _FakeAccounts([account(openingDate: openedOn)]);
      final envelopes = _FakeEnvelopes([envelope()]);
      final rows = _FakeTransactions([purchase(minor: 20000, on: openedOn)]);

      await spendSync(accounts, rows, envelopes).sync(groceriesId);

      // The boundary is `!isBefore`, not `isAfter`. `openingBalanceDate` is the
      // instant the figure was stated - see `openingBalanceInstant` - and only
      // transactions *before* it are inside the figure. Reading the boundary
      // the other way would swallow the whole opening day for a user who
      // back-dated their opening balance to midnight.
      expect(envelopes.spentOf(groceriesId), Money.egp(20000));
    });

    test('an account that never stated an opening date spends everything, as '
        'it did before v8', () async {
      final accounts = _FakeAccounts([account()]);
      final envelopes = _FakeEnvelopes([envelope()]);
      final rows = _FakeTransactions([
        purchase(minor: 50000, on: beforeOpening),
        purchase(minor: 20000, on: afterOpening),
      ]);

      await spendSync(accounts, rows, envelopes).sync(groceriesId);

      // Null is "beginning of time", which is what every account migrated into
      // v8 carries. Reading it as "exclude everything" would empty every
      // envelope in the app on the morning of the upgrade.
      expect(envelopes.spentOf(groceriesId), Money.egp(70000));
    });

    test('each row is judged against its own account, not the envelope\'s '
        'first one', () async {
      // One envelope, two accounts, two opening dates. The same transaction
      // date is inside one account's opening figure and outside the other's.
      final accounts = _FakeAccounts([
        account(id: bankId, openingDate: DateTime(2026, 8, 24)),
        account(id: cardId, openingDate: DateTime(2026, 7, 1)),
      ]);
      final envelopes = _FakeEnvelopes([envelope()]);
      final rows = _FakeTransactions([
        purchase(minor: 10000, on: DateTime(2026, 8, 10)),
        purchase(minor: 25000, on: DateTime(2026, 8, 10), accountId: cardId),
      ]);

      await spendSync(accounts, rows, envelopes).sync(groceriesId);

      // Only the second account's charge. Judging both against whichever
      // account happened to come first drops both (E£0.00) or keeps both
      // (E£350.00), and neither is the answer.
      expect(envelopes.spentOf(groceriesId), Money.egp(25000));
      expect(envelopes.spentOf(groceriesId), isNot(Money.zeroEgp));
      expect(envelopes.spentOf(groceriesId), isNot(Money.egp(35000)));
    });

    test('a refund from before the opening date is not given back either',
        () async {
      final accounts = _FakeAccounts([account(openingDate: openedOn)]);
      final envelopes = _FakeEnvelopes([envelope()]);
      final rows = _FakeTransactions([
        purchase(minor: 20000, on: afterOpening),
        Transaction(
          id: TransactionId.generate(),
          accountId: bankId,
          envelopeId: groceriesId,
          transactionType: TransactionType.refund,
          amount: Money.egp(15000),
          transactionDate: beforeOpening,
          source: TransactionSource.androidSms,
          status: TransactionStatus.confirmed,
          createdAt: beforeOpening,
          updatedAt: beforeOpening,
        ),
      ]);

      await spendSync(accounts, rows, envelopes).sync(groceriesId);

      // The refund is inside the opening figure exactly as the purchase it
      // reverses was. Giving the budget back for it while refusing to take it
      // in the first place would credit the envelope out of nothing.
      expect(envelopes.spentOf(groceriesId), Money.egp(20000));
    });

    test('the rows that were already excluded still are', () async {
      final accounts = _FakeAccounts([account(openingDate: openedOn)]);
      final envelopes = _FakeEnvelopes([envelope()]);
      final rows = _FakeTransactions([
        purchase(minor: 20000, on: afterOpening),
        purchase(minor: 90000, on: afterOpening)
            .copyWith(status: TransactionStatus.ignored),
        Transaction(
          id: TransactionId.generate(),
          accountId: bankId,
          envelopeId: groceriesId,
          transactionType: TransactionType.purchase,
          amount: Money.fromMajor(60, Currency.usd),
          transactionDate: afterOpening,
          source: TransactionSource.androidSms,
          status: TransactionStatus.confirmed,
          createdAt: afterOpening,
          updatedAt: afterOpening,
        ),
      ]);

      await spendSync(accounts, rows, envelopes).sync(groceriesId);

      // This change adds a filter. The ignored row and the foreign-currency row
      // were excluded before it and must still be.
      expect(envelopes.spentOf(groceriesId), Money.egp(20000));
    });
  });

  group('EnvelopeSpendSync query cost', () {
    test('one sync reads the accounts once, however many rows it weighs',
        () async {
      final accounts = _FakeAccounts([account(openingDate: openedOn)]);
      final envelopes = _FakeEnvelopes([envelope()]);
      final rows = _FakeTransactions([
        for (var i = 0; i < 20; i++) purchase(minor: 1000, on: afterOpening),
      ]);

      await spendSync(accounts, rows, envelopes).sync(groceriesId);

      // Not twenty. Resolving an account per transaction is an N+1 query on a
      // path that runs after every single transaction the user enters.
      expect(accounts.getAllCalls, 1);
    });

    test('an envelope with no rows reads the accounts not at all', () async {
      final accounts = _FakeAccounts([account(openingDate: openedOn)]);
      final envelopes = _FakeEnvelopes([envelope()]);

      await spendSync(accounts, _FakeTransactions(const []), envelopes)
          .sync(groceriesId);

      expect(accounts.getAllCalls, 0);
    });

    test('a sweep over three envelopes reads them once for the batch',
        () async {
      final accounts = _FakeAccounts([account(openingDate: openedOn)]);
      final envelopes = _FakeEnvelopes([
        envelope(),
        envelope(id: fuelId),
      ]);
      final rows = _FakeTransactions([
        purchase(minor: 1000, on: afterOpening),
        purchase(minor: 1000, on: afterOpening, envelopeId: fuelId),
      ]);

      await spendSync(accounts, rows, envelopes)
          .syncAll(<EnvelopeId>[groceriesId, fuelId]);

      expect(accounts.getAllCalls, 1);
    });
  });

  group('InsightsService and the opening balance date', () {
    test('spending from before the opening date is not reported', () async {
      final accounts = _FakeAccounts([account(openingDate: openedOn)]);
      final rows = _FakeTransactions([
        purchase(minor: 50000, on: beforeOpening),
        purchase(minor: 20000, on: afterOpening),
      ]);

      final summary = await summarise(accounts, rows);

      // The user typed their balance on the 24th. Insights must not then show
      // them a month of spending that balance already accounts for.
      expect(summary.totalExpenses, Money.egp(20000));
      expect(summary.transactionCount, 1);
    });

    test('spending dated exactly on the opening date is reported', () async {
      final accounts = _FakeAccounts([account(openingDate: openedOn)]);
      final rows = _FakeTransactions([purchase(minor: 20000, on: openedOn)]);

      final summary = await summarise(accounts, rows);

      expect(summary.totalExpenses, Money.egp(20000));
    });

    test('an account that never stated one reports everything, as it did '
        'before v8', () async {
      final accounts = _FakeAccounts([account()]);
      final rows = _FakeTransactions([
        purchase(minor: 50000, on: beforeOpening),
        purchase(minor: 20000, on: afterOpening),
      ]);

      final summary = await summarise(accounts, rows);

      expect(summary.totalExpenses, Money.egp(70000));
    });

    test('each row is judged against its own account', () async {
      final accounts = _FakeAccounts([
        account(id: bankId, openingDate: DateTime(2026, 8, 24)),
        account(id: cardId, openingDate: DateTime(2026, 7, 1)),
      ]);
      final rows = _FakeTransactions([
        purchase(minor: 10000, on: DateTime(2026, 8, 10)),
        purchase(minor: 25000, on: DateTime(2026, 8, 10), accountId: cardId),
      ]);

      final summary = await summarise(accounts, rows);

      expect(summary.totalExpenses, Money.egp(25000));
    });

    test('the per-envelope breakdown drops the same rows as the summary',
        () async {
      final accounts = _FakeAccounts([account(openingDate: openedOn)]);
      final rows = _FakeTransactions([
        purchase(minor: 50000, on: beforeOpening),
        purchase(minor: 20000, on: afterOpening),
      ]);
      final service = InsightsService(
        transactionRepository: rows,
        envelopeRepository: _FakeEnvelopes([envelope()]),
        accountRepository: accounts,
      );

      final breakdown = await service.getEnvelopeBreakdown(
        startDate: DateTime(2026, 7, 1),
        endDate: DateTime(2026, 9, 1),
        periodId: periodId,
      );

      // The two are read side by side on one screen. A breakdown totalling more
      // than the summary above it has nothing on screen to explain itself.
      expect(breakdown.single.amountSpent, Money.egp(20000));
    });
  });

  group('both sides of the unallocated pool move together', () {
    /// Runs the two syncs the way a transaction does, then works out the pool
    /// exactly as `unallocatedMoneyProvider` and `BudgetCycleService` do.
    Future<Money?> poolAfterSyncing(List<Transaction> ledger) async {
      final accounts = _FakeAccounts([account(openingDate: openedOn)]);
      final envelopes = _FakeEnvelopes([envelope()]);
      final rows = _FakeTransactions(ledger);

      await AccountBalanceSync(
        accountRepository: accounts,
        transactionRepository: rows,
      ).syncEvery();
      await spendSync(accounts, rows, envelopes).sync(groceriesId);

      return deriveUnallocatedMoney(
        activeAccounts: accounts.all,
        periodEnvelopes: envelopes.all,
      );
    }

    test('a backfill of pre-opening rows leaves the pool where it was',
        () async {
      final recent = purchase(minor: 20000, on: afterOpening);

      final withoutBackfill = await poolAfterSyncing([recent]);
      final withBackfill = await poolAfterSyncing([
        recent,
        purchase(minor: 50000, on: beforeOpening),
        purchase(minor: 130000, on: DateTime(2026, 6, 12)),
      ]);

      // The figure the cycle sweep banks. It must not move because the user let
      // the scanner read further back: those purchases are inside the opening
      // balance on the account side and must be inside it on the envelope side
      // too.
      //
      // | side       | no backfill | with backfill |
      // |---|---|---|
      // | accounts   | 9,800.00    | 9,800.00      |
      // | envelopes  | 2,800.00    | 2,800.00      |
      // | **pool**   | **7,000.00**| **7,000.00**  |
      //
      // Drop the filter from `EnvelopeSpendSync` alone and the envelope side
      // falls to 1,000.00 while the account side holds, so the pool reads
      // 8,800.00 - E£1,800.00 of somebody's money conjured into the sweep by
      // nothing but a longer scan window.
      expect(withBackfill, withoutBackfill);
      expect(withBackfill, Money.egp(700000));
    });

    test('and post-opening spending still moves neither', () async {
      // The control. Spending *after* the opening date comes off both sides at
      // once and so leaves the pool alone - which is what makes the pool mean
      // "unbudgeted" rather than "unspent". If this passed only because both
      // sides were frozen, the test above would prove nothing.
      final before = await poolAfterSyncing([]);
      final after = await poolAfterSyncing([
        purchase(minor: 20000, on: afterOpening),
      ]);

      expect(after, before);
      expect(after, Money.egp(700000));
    });
  });
}

/// Stand-in for the accounts table, counting reads so a test can pin the query
/// cost of the opening-date rule.
class _FakeAccounts implements AccountRepository {
  _FakeAccounts(List<Account> accounts) : _accounts = [...accounts];

  List<Account> _accounts;

  /// How many times the whole table has been read.
  int getAllCalls = 0;

  List<Account> get all => List<Account>.of(_accounts);

  @override
  Future<List<Account>> getAll() async {
    getAllCalls++;
    return List<Account>.of(_accounts);
  }

  @override
  Future<Account?> getById(AccountId id) async {
    for (final account in _accounts) {
      if (account.id == id) return account;
    }
    return null;
  }

  @override
  Future<void> updateBalance(AccountId id, Money newBalance) async {
    _accounts = [
      for (final account in _accounts)
        if (account.id == id)
          account.copyWith(currentBalance: newBalance)
        else
          account,
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}

/// Stand-in for the transactions table. The three queries are filtered here the
/// way the SQL filters them, so a test exercises the service's own reasoning
/// rather than a list handed to it.
class _FakeTransactions implements TransactionRepository {
  _FakeTransactions(this._rows);

  final List<Transaction> _rows;

  @override
  Future<List<Transaction>> getByEnvelope(EnvelopeId id) async =>
      _rows.where((tx) => tx.envelopeId == id).toList();

  @override
  Future<List<Transaction>> getByDateRange(
    DateTime start,
    DateTime end,
  ) async {
    return _rows
        .where((tx) =>
            !tx.transactionDate.isBefore(start) &&
            !tx.transactionDate.isAfter(end))
        .toList();
  }

  @override
  Future<List<Transaction>> getAffectingAccount(AccountId id) async {
    return _rows
        .where((tx) => tx.accountId == id || tx.transferToAccountId == id)
        .toList();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}

/// Stand-in for the envelopes table. A write through `updateSpentAmount` is
/// visible to the next read, so the alert evaluation that runs after the spend
/// is stored sees the figure it is meant to.
class _FakeEnvelopes implements EnvelopeRepository {
  _FakeEnvelopes(List<Envelope> envelopes)
      : _envelopes = {for (final e in envelopes) e.id: e};

  final Map<EnvelopeId, Envelope> _envelopes;
  final Map<EnvelopeId, int> _levels = {};

  List<Envelope> get all => _envelopes.values.toList();

  Money spentOf(EnvelopeId id) => _envelopes[id]!.spentAmount;

  @override
  Future<Envelope?> getById(EnvelopeId id) async => _envelopes[id];

  @override
  Future<List<Envelope>> getByBudgetPeriod(BudgetPeriodId id) async => all;

  @override
  Future<void> updateSpentAmount(EnvelopeId id, Money amount) async {
    final existing = _envelopes[id];
    if (existing == null) return;
    _envelopes[id] = existing.copyWith(spentAmount: amount);
  }

  @override
  Future<int> getAlertLevel(EnvelopeId id) async => _levels[id] ?? 0;

  @override
  Future<void> setAlertLevel(EnvelopeId id, int level) async {
    _levels[id] = level;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}
