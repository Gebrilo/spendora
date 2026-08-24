import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:spendora/application/providers/repository_providers.dart';
import 'package:spendora/application/providers/transaction_actions.dart';
import 'package:spendora/application/services/budget/envelope_period_scope.dart';
import 'package:spendora/application/services/budget/envelope_spend_sync.dart';
import 'package:spendora/application/services/categorization/categorization_engine.dart';
import 'package:spendora/application/services/message_ingestion/message_ingestion.dart';
import 'package:spendora/application/services/parsing/message_parser_registry.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/entities/budget_period.dart';
import 'package:spendora/domain/entities/envelope.dart';
import 'package:spendora/domain/entities/merchant_rule.dart';
import 'package:spendora/domain/entities/raw_financial_message.dart';
import 'package:spendora/domain/entities/transaction.dart';
import 'package:spendora/domain/enums/enums.dart';
import 'package:spendora/domain/repositories/account_repository.dart';
import 'package:spendora/domain/repositories/envelope_repository.dart';
import 'package:spendora/domain/repositories/merchant_rule_repository.dart';
import 'package:spendora/domain/repositories/transaction_repository.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';

import '../../test_utils/fake_budget_periods.dart';

/// An envelope belongs to a period, and a transaction spends it only if the
/// transaction happened in that period.
///
/// **The user this is about.** They install the app in August, set up a budget,
/// and let the background sweep read the ninety days of SMS it reads by default.
/// Their August envelopes were immediately spent down by June and July's
/// purchases - which nothing on screen could explain, because Insights is
/// date-filtered and Home's transaction list is period-filtered, so the
/// inflating rows appeared on neither while sitting inside envelope **Spent**.
/// At the end of the month `_closeCycle` banked `availableAmount`, computed from
/// that inflated spend, so the wrong figure was swept into savings as real
/// money.
///
/// **Both halves, and why neither is redundant.** The summation filter is what
/// repairs rows already written wrongly - they simply stop counting, with no
/// migration - and the assignment paths are what stop a new row being filed
/// where it will never count, which would be a silent no-op.
///
/// **The boundary.** Inclusive at both ends, on the calendar day, which is
/// `BudgetPeriod.containsDate` reused rather than rewritten. It agrees with
/// `getByDate`'s SQL and with the convention `opening_balance_window.dart` sets
/// for the budget's other date boundary: exactly-on is in.
void main() {
  final march = BudgetPeriod.forMonth(year: 2026, month: 3);
  final august = BudgetPeriod.forMonth(year: 2026, month: 8, isCurrent: true);

  const bankId = AccountId('acc-bank');
  const marchGroceriesId = EnvelopeId('env-groceries-march');
  const augustGroceriesId = EnvelopeId('env-groceries-august');
  const augustFuelId = EnvelopeId('env-fuel-august');
  const orphanId = EnvelopeId('env-orphan');

  final inMarch = DateTime(2026, 3, 15);
  final inAugust = DateTime(2026, 8, 10);

  Account account({DateTime? openingDate}) => Account(
        id: bankId,
        name: 'Bank',
        type: AccountType.bank,
        accountClass: AccountClass.asset,
        currentBalance: Money.egp(1000000),
        openingBalance: Money.egp(1000000),
        openingBalanceDate: openingDate,
        currency: Currency.egp,
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
      );

  Envelope envelope({
    required EnvelopeId id,
    required BudgetPeriodId periodId,
    String name = 'Groceries',
    EnvelopeKind kind = EnvelopeKind.spending,
    int allocatedMinor = 300000,
  }) {
    return Envelope(
      id: id,
      name: name,
      icon: 'shopping_cart',
      kind: kind,
      budgetPeriodId: periodId,
      allocatedAmount: Money.egp(allocatedMinor),
      spentAmount: Money.zeroEgp,
      rolloverMode: RolloverMode.positiveOnly,
      rolloverAmount: Money.zeroEgp,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );
  }

  Transaction row({
    required int minor,
    required DateTime on,
    EnvelopeId envelopeId = augustGroceriesId,
    TransactionType type = TransactionType.purchase,
    TransactionStatus status = TransactionStatus.confirmed,
    Currency currency = Currency.egp,
  }) {
    return Transaction(
      id: TransactionId.generate(),
      accountId: bankId,
      envelopeId: envelopeId,
      transactionType: type,
      amount: Money.fromMinor(minor, currency),
      transactionDate: on,
      source: TransactionSource.androidSms,
      status: status,
      createdAt: on,
      updatedAt: on,
    );
  }

  EnvelopeSpendSync spendSync(
    _FakeAccounts accounts,
    _FakeTransactions rows,
    _FakeEnvelopes envelopes,
    FakeBudgetPeriods periods,
  ) {
    return EnvelopeSpendSync(
      envelopeRepository: envelopes,
      transactionRepository: rows,
      accountRepository: accounts,
      periodRepository: periods,
    );
  }

  // ---------------------------------------------------------------------------
  group('EnvelopeSpendSync counts only the envelope period', () {
    test('a purchase from an earlier period does not spend this month',
        () async {
      final accounts = _FakeAccounts([account()]);
      final envelopes = _FakeEnvelopes([
        envelope(id: augustGroceriesId, periodId: august.id),
      ]);
      final rows = _FakeTransactions([
        row(minor: 50000, on: inMarch),
        row(minor: 20000, on: inAugust),
      ]);

      await spendSync(accounts, rows, envelopes, FakeBudgetPeriods([august]))
          .sync(augustGroceriesId);

      // E£200.00, not E£700.00. The March charge is March's money; it is what a
      // ninety-day backfill brings in by the hundred, and it used to land here
      // in full.
      expect(envelopes.spentOf(augustGroceriesId), Money.egp(20000));
    });

    test("an earlier period's envelope still counts its own rows", () async {
      final accounts = _FakeAccounts([account()]);
      final envelopes = _FakeEnvelopes([
        envelope(id: marchGroceriesId, periodId: march.id),
      ]);
      final rows = _FakeTransactions([
        row(minor: 50000, on: inMarch, envelopeId: marchGroceriesId),
        row(minor: 20000, on: inAugust, envelopeId: marchGroceriesId),
      ]);

      await spendSync(
        accounts,
        rows,
        envelopes,
        FakeBudgetPeriods([march, august]),
      ).sync(marchGroceriesId);

      // The complement of the test above, and the reason it proves something:
      // the filter is a window, not a blanket refusal to count old rows.
      expect(envelopes.spentOf(marchGroceriesId), Money.egp(50000));
    });

    test('a purchase dated exactly on the period start is counted', () async {
      final accounts = _FakeAccounts([account()]);
      final envelopes = _FakeEnvelopes([
        envelope(id: augustGroceriesId, periodId: august.id),
      ]);
      final rows = _FakeTransactions([
        row(minor: 20000, on: august.startDate),
      ]);

      await spendSync(accounts, rows, envelopes, FakeBudgetPeriods([august]))
          .sync(augustGroceriesId);

      // Inclusive, matching `opening_balance_window.dart`'s exactly-on rule and
      // `getByDate`'s `start_date <= d`. Periods tile the calendar, so the day
      // this excluded would belong to no period at all.
      expect(envelopes.spentOf(augustGroceriesId), Money.egp(20000));
    });

    test('a purchase late on the last day of the period is counted', () async {
      final accounts = _FakeAccounts([account()]);
      final envelopes = _FakeEnvelopes([
        envelope(id: augustGroceriesId, periodId: august.id),
      ]);
      final rows = _FakeTransactions([
        row(
          minor: 20000,
          on: august.endDate.add(const Duration(hours: 23, minutes: 59)),
        ),
      ]);

      await spendSync(accounts, rows, envelopes, FakeBudgetPeriods([august]))
          .sync(augustGroceriesId);

      // `endDate` is stored at midnight, so a plain instant comparison would
      // lose every purchase made on the last day of the cycle - the busiest day
      // of a salary-cycle month. `containsDate` truncates to the calendar day
      // first, which is why this counts.
      expect(envelopes.spentOf(augustGroceriesId), Money.egp(20000));
    });

    test('the day either side of the period is not counted', () async {
      final accounts = _FakeAccounts([account()]);
      final envelopes = _FakeEnvelopes([
        envelope(id: augustGroceriesId, periodId: august.id),
      ]);
      final rows = _FakeTransactions([
        row(
          minor: 11000,
          on: august.startDate.subtract(const Duration(days: 1)),
        ),
        row(minor: 13000, on: august.endDate.add(const Duration(days: 1))),
      ]);

      await spendSync(accounts, rows, envelopes, FakeBudgetPeriods([august]))
          .sync(augustGroceriesId);

      // The other side of the boundary tests above. Inclusive at both ends is a
      // choice; inclusive of the neighbouring days would double-count, because
      // the next period starts the day after `endDate`.
      expect(envelopes.spentOf(augustGroceriesId), Money.zeroEgp);
    });

    test('an envelope naming a period that cannot be read counts everything',
        () async {
      final accounts = _FakeAccounts([account()]);
      final envelopes = _FakeEnvelopes([
        envelope(id: orphanId, periodId: const BudgetPeriodId('gone')),
      ]);
      final rows = _FakeTransactions([
        row(minor: 50000, on: inMarch, envelopeId: orphanId),
        row(minor: 20000, on: inAugust, envelopeId: orphanId),
      ]);

      await spendSync(accounts, rows, envelopes, FakeBudgetPeriods([august]))
          .sync(orphanId);

      // A dangling `budgetPeriodId` is a failed lookup, not evidence that the
      // rows are wrong. Dropping them would report money still available that
      // has already gone - the louder of the two failures. Same answer a null
      // account gets in `countsAfterOpeningBalance`.
      expect(envelopes.spentOf(orphanId), Money.egp(70000));
    });

    test('a refund from another period does not give this budget back',
        () async {
      final accounts = _FakeAccounts([account()]);
      final envelopes = _FakeEnvelopes([
        envelope(id: augustGroceriesId, periodId: august.id),
      ]);
      final rows = _FakeTransactions([
        row(minor: 20000, on: inAugust),
        row(minor: 15000, on: inMarch, type: TransactionType.refund),
      ]);

      await spendSync(accounts, rows, envelopes, FakeBudgetPeriods([august]))
          .sync(augustGroceriesId);

      // The refund reverses a purchase this envelope was never charged for.
      // Crediting it would hand August budget out of March's money.
      expect(envelopes.spentOf(augustGroceriesId), Money.egp(20000));
    });

    test('income into a savings envelope from another period is not a '
        'contribution', () async {
      final accounts = _FakeAccounts([account()]);
      final envelopes = _FakeEnvelopes([
        envelope(
          id: augustGroceriesId,
          periodId: august.id,
          name: 'Holiday',
          kind: EnvelopeKind.savings,
        ),
      ]);
      final rows = _FakeTransactions([
        row(minor: 30000, on: inMarch, type: TransactionType.income),
      ]);

      await spendSync(accounts, rows, envelopes, FakeBudgetPeriods([august]))
          .sync(augustGroceriesId);

      // The savings-income rule is preserved but scoped like everything else:
      // money paid in during March belongs to March's pot, which was carried
      // across as rollover rather than re-counted here.
      expect(envelopes.spentOf(augustGroceriesId), Money.zeroEgp);
    });

    test('the rows that were already excluded still are', () async {
      final accounts = _FakeAccounts([account()]);
      final envelopes = _FakeEnvelopes([
        envelope(id: augustGroceriesId, periodId: august.id),
      ]);
      final rows = _FakeTransactions([
        row(minor: 20000, on: inAugust),
        row(minor: 90000, on: inAugust, status: TransactionStatus.ignored),
        row(minor: 6000, on: inAugust, currency: Currency.usd),
      ]);

      await spendSync(accounts, rows, envelopes, FakeBudgetPeriods([august]))
          .sync(augustGroceriesId);

      // This change adds a filter. The ignored row and the foreign-currency row
      // were excluded before it and must still be.
      expect(envelopes.spentOf(augustGroceriesId), Money.egp(20000));
    });

    test('the opening-balance rule still applies inside the period', () async {
      final accounts = _FakeAccounts([account(openingDate: DateTime(2026, 8, 20))]);
      final envelopes = _FakeEnvelopes([
        envelope(id: augustGroceriesId, periodId: august.id),
      ]);
      final rows = _FakeTransactions([
        row(minor: 50000, on: inAugust),
        row(minor: 20000, on: DateTime(2026, 8, 25)),
      ]);

      await spendSync(accounts, rows, envelopes, FakeBudgetPeriods([august]))
          .sync(augustGroceriesId);

      // Both filters, not one instead of the other. The 10th is inside August
      // and inside the balance the user typed on the 20th, so it is dropped by
      // the opening rule while the period rule keeps it.
      expect(envelopes.spentOf(augustGroceriesId), Money.egp(20000));
    });
  });

  // ---------------------------------------------------------------------------
  group('EnvelopeSpendSync query cost', () {
    test('one sync reads the periods once, however many rows it weighs',
        () async {
      final accounts = _FakeAccounts([account()]);
      final envelopes = _FakeEnvelopes([
        envelope(id: augustGroceriesId, periodId: august.id),
      ]);
      final periods = FakeBudgetPeriods([august]);
      final rows = _FakeTransactions([
        for (var i = 0; i < 20; i++) row(minor: 1000, on: inAugust),
      ]);

      await spendSync(accounts, rows, envelopes, periods)
          .sync(augustGroceriesId);

      // Not twenty, and not one per envelope: this runs after every single
      // transaction the user enters.
      expect(periods.getAllCalls, 1);
    });

    test('an envelope with no rows reads the periods not at all', () async {
      final accounts = _FakeAccounts([account()]);
      final envelopes = _FakeEnvelopes([
        envelope(id: augustGroceriesId, periodId: august.id),
      ]);
      final periods = FakeBudgetPeriods([august]);

      await spendSync(accounts, _FakeTransactions(const []), envelopes, periods)
          .sync(augustGroceriesId);

      expect(periods.getAllCalls, 0);
    });

    test('a sweep over two envelopes reads them once for the batch', () async {
      final accounts = _FakeAccounts([account()]);
      final envelopes = _FakeEnvelopes([
        envelope(id: augustGroceriesId, periodId: august.id),
        envelope(id: augustFuelId, periodId: august.id, name: 'Fuel'),
      ]);
      final periods = FakeBudgetPeriods([august]);
      final rows = _FakeTransactions([
        row(minor: 1000, on: inAugust),
        row(minor: 1000, on: inAugust, envelopeId: augustFuelId),
      ]);

      await spendSync(accounts, rows, envelopes, periods)
          .syncAll(<EnvelopeId>[augustGroceriesId, augustFuelId]);

      // A background sweep syncs every envelope in the period. A period index
      // rebuilt per envelope would make that N reads of the whole table.
      expect(periods.getAllCalls, 1);
    });

    test('an envelope holding only out-of-period rows reads no accounts',
        () async {
      final accounts = _FakeAccounts([account()]);
      final envelopes = _FakeEnvelopes([
        envelope(id: augustGroceriesId, periodId: august.id),
      ]);
      final rows = _FakeTransactions([row(minor: 50000, on: inMarch)]);

      await spendSync(accounts, rows, envelopes, FakeBudgetPeriods([august]))
          .sync(augustGroceriesId);

      // The period filter runs first precisely so that the cheaper answer costs
      // less: with nothing left to weigh there is no opening date to weigh it
      // against.
      expect(accounts.getAllCalls, 0);
    });
  });

  // ---------------------------------------------------------------------------
  group('ingestion files a message against its own date', () {
    /// A CIB card purchase at [merchant], dated [day]/[month]/[year] in the
    /// body. Verified against `CibMessageParser`: this shape classifies as a
    /// purchase and the merchant survives extraction verbatim.
    RawFinancialMessage purchaseSms({
      required int day,
      required int month,
      required int year,
      String merchant = 'CARREFOUR MAADI',
    }) {
      final dd = day.toString().padLeft(2, '0');
      final mm = month.toString().padLeft(2, '0');
      return RawFinancialMessage.fromSms(
        body: 'Your card ending 1234 was charged EGP 250.50 at $merchant '
            'on $dd/$mm/$year.',
        sender: 'CIB',
        receivedAt: DateTime(2026, 8, 20, 9),
      );
    }

    late _FakeAccounts accounts;
    late _FakeTransactions rows;
    late _FakeEnvelopes envelopes;

    MessageIngestionService service(FakeBudgetPeriods periods) {
      return MessageIngestionService(
        parserRegistry: MessageParserRegistry(),
        categorizationEngine: CategorizationEngine(
          ruleRepository: _FakeRules(const []),
          envelopeRepository: envelopes,
        ),
        transactionRepository: rows,
        accountRepository: accounts,
        budgetPeriodRepository: periods,
        envelopeSpendSync: spendSync(accounts, rows, envelopes, periods),
      );
    }

    setUp(() {
      accounts = _FakeAccounts([account()]);
      rows = _FakeTransactions([]);
      envelopes = _FakeEnvelopes([
        envelope(id: marchGroceriesId, periodId: march.id),
        envelope(id: augustGroceriesId, periodId: august.id),
      ]);
    });

    test('a back-dated purchase reaches its own period\'s envelope', () async {
      final result = await service(FakeBudgetPeriods([march, august]))
          .processMessage(purchaseSms(day: 15, month: 3, year: 2026));

      expect(result, isA<IngestionSuccess>());
      // March's Groceries, not August's. The first sweep after install reads
      // ninety days of these; categorizing against `ensureCurrentPeriod` sent
      // every one of them into the current month.
      expect(rows.single.envelopeId, marchGroceriesId);
      expect(rows.single.envelopeId, isNot(augustGroceriesId));
    });

    test('a purchase in the current period still reaches this month',
        () async {
      await service(FakeBudgetPeriods([march, august]))
          .processMessage(purchaseSms(day: 10, month: 8, year: 2026));

      // The control. Scoping to the row's own date must not stop the ordinary
      // case working, which is a message about a purchase made today.
      expect(rows.single.envelopeId, augustGroceriesId);
    });

    test('the spend lands in the period that holds the row', () async {
      await service(FakeBudgetPeriods([march, august]))
          .processMessage(purchaseSms(day: 15, month: 3, year: 2026));

      // End to end: filed into March and summed by March. Under the old
      // behaviour the same message showed as E£250.50 of August spending.
      expect(envelopes.spentOf(marchGroceriesId), Money.egp(25050));
      expect(envelopes.spentOf(augustGroceriesId), Money.zeroEgp);
    });

    test('a purchase predating every period is stored uncategorised, and '
        'confirmed', () async {
      final result = await service(FakeBudgetPeriods([august]))
          .processMessage(purchaseSms(day: 15, month: 3, year: 2026));

      // No period contains March, so there is no envelope this could correctly
      // be filed in and none is invented - nor is a period with no allocations
      // fabricated to hold it, which would render every historical envelope
      // massively overspent.
      expect(rows.single.envelopeId, isNull);
      // Confirmed rather than flagged, and this is the deliberate half: the
      // first sweep after install would otherwise put ninety days of purchases
      // into the review inbox at once, asking for a decision the user cannot
      // make. The row still counts towards the account balance, which is where
      // the money actually went.
      expect(rows.single.status, TransactionStatus.confirmed);
      expect((result as IngestionSuccess).needsReview, isFalse);
    });

    test('such a row still carries the canonical merchant spelling', () async {
      await service(FakeBudgetPeriods([august]))
          .processMessage(purchaseSms(day: 15, month: 3, year: 2026));

      // Uncategorised is not unparsed. The user can find and file it later, and
      // a learned rule made then will match the same normalized name.
      expect(rows.single.merchantNormalized, 'Carrefour');
    });

    test('a row whose period exists but has no matching envelope still goes '
        'to review', () async {
      envelopes = _FakeEnvelopes([
        envelope(id: augustGroceriesId, periodId: august.id),
      ]);

      await service(FakeBudgetPeriods([march, august]))
          .processMessage(purchaseSms(day: 15, month: 3, year: 2026));

      // Unchanged behaviour, and the line the confirmed-uncategorised decision
      // is drawn against: here the period is real, so the user genuinely can
      // pick one of its envelopes.
      expect(rows.single.envelopeId, isNull);
      expect(rows.single.status, TransactionStatus.needsReview);
    });
  });

  // ---------------------------------------------------------------------------
  group('a merchant rule is carried into the period being filed', () {
    late _FakeEnvelopes envelopes;

    setUp(() {
      envelopes = _FakeEnvelopes([
        envelope(id: marchGroceriesId, periodId: march.id),
        envelope(id: augustGroceriesId, periodId: august.id),
      ]);
    });

    CategorizationEngine engine(List<MerchantRule> rules) => CategorizationEngine(
          ruleRepository: _FakeRules(rules),
          envelopeRepository: envelopes,
        );

    MerchantRule learned(EnvelopeId envelopeId) => MerchantRule.learned(
          merchantPattern: 'ateam',
          envelopeId: envelopeId,
        );

    test('a rule learned last period names this period\'s envelope', () async {
      final result = await engine([learned(marchGroceriesId)])
          .categorize('ATEAM', august.id);

      // The rule stores a bare envelope id, frozen when the user confirmed it,
      // and envelopes are cloned under new ids every cycle. Returning it raw is
      // how an August purchase came to rewrite March's `spent_amount_minor` -
      // a figure whose leftover `_closeCycle` had already banked.
      expect(result.envelopeId, augustGroceriesId);
      expect(result.source, CategorizationSource.learnedRule);
    });

    test('a rule with no counterpart in the period falls through', () async {
      envelopes = _FakeEnvelopes([
        envelope(id: marchGroceriesId, periodId: march.id),
        envelope(id: augustFuelId, periodId: august.id, name: 'Fuel'),
      ]);

      final result = await engine([learned(marchGroceriesId)])
          .categorize('ATEAM', august.id);

      // Falls through to "no match" rather than reaching across the boundary.
      // Same answer the shipped merchant table already gave a budget with no
      // Fuel envelope.
      expect(result.envelopeId, isNull);
      expect(result.source, CategorizationSource.none);
    });

    test('the kind is part of the match', () async {
      envelopes = _FakeEnvelopes([
        envelope(id: marchGroceriesId, periodId: march.id),
        envelope(
          id: augustGroceriesId,
          periodId: august.id,
          kind: EnvelopeKind.savings,
        ),
      ]);

      final result = await engine([learned(marchGroceriesId)])
          .categorize('ATEAM', august.id);

      // A savings envelope of the same name runs the other way - money in, not
      // out - so filing a purchase into it inverts the arithmetic rather than
      // merely misplacing it.
      expect(result.envelopeId, isNull);
    });

    test('a rule naming an envelope in the period is returned unchanged',
        () async {
      final result = await engine([learned(augustGroceriesId)])
          .categorize('ATEAM', august.id);

      expect(result.envelopeId, augustGroceriesId);
      // And on the fast path: the envelope was already in the period's list, so
      // nothing had to be read to find its name.
      expect(envelopes.getByIdCalls, 0);
    });

    test('a null period yields no envelope but keeps the merchant name',
        () async {
      final result =
          await engine([learned(augustGroceriesId)]).categorize('ATEAM', null);

      // "The transaction predates the user's budget history." There is nothing
      // to file it in, and no query is issued looking for one.
      expect(result.envelopeId, isNull);
      expect(result.merchantNormalized, 'Ateam');
      expect(envelopes.periodReads, 0);
    });

    test('one categorize reads the period envelopes at most once', () async {
      // 'Rahma Cafe' matches no rule and no shipped-table brand, so it reaches
      // the heuristics, which scan fifteen keywords.
      await engine(const []).categorize('Rahma Cafe', august.id);

      // Not once per keyword. This runs per SMS, and a batch import is hundreds
      // of them.
      expect(envelopes.periodReads, 1);
    });
  });

  // ---------------------------------------------------------------------------
  group('assigning an envelope out of period is refused', () {
    late _FakeAccounts accounts;
    late _FakeTransactions rows;
    late _FakeEnvelopes envelopes;
    late ProviderContainer container;

    Transaction marchPurchase() =>
        row(minor: 25000, on: inMarch).clearEnvelope();

    void build({List<BudgetPeriod> periods = const []}) {
      accounts = _FakeAccounts([account()]);
      rows = _FakeTransactions([]);
      envelopes = _FakeEnvelopes([
        envelope(id: marchGroceriesId, periodId: march.id),
        envelope(id: augustGroceriesId, periodId: august.id),
        envelope(id: orphanId, periodId: const BudgetPeriodId('gone')),
      ]);
      final periodRepo = FakeBudgetPeriods([...periods]);

      container = ProviderContainer(overrides: [
        accountRepositoryProvider.overrideWithValue(accounts),
        transactionRepositoryProvider.overrideWithValue(rows),
        envelopeRepositoryProvider.overrideWithValue(envelopes),
        budgetPeriodRepositoryProvider.overrideWithValue(periodRepo),
        // Overridden only because the real provider pulls in the notification
        // dispatcher; the sync itself is genuine.
        envelopeSpendSyncProvider.overrideWithValue(
          spendSync(accounts, rows, envelopes, periodRepo),
        ),
      ]);
      addTearDown(container.dispose);
    }

    TransactionActions actions() => container.read(transactionActionsProvider);

    test('a March purchase cannot be filed in an August envelope', () async {
      build(periods: [march, august]);
      final transaction = marchPurchase();
      rows.add(transaction);

      await expectLater(
        actions().assignEnvelope(transaction, augustGroceriesId),
        throwsArgumentError,
      );
    });

    test('and the closed period it would have rewritten is untouched',
        () async {
      build(periods: [march, august]);
      // August has already been closed out: its Groceries envelope holds a
      // spend figure whose leftover was swept into savings.
      await envelopes.updateSpentAmount(augustGroceriesId, Money.egp(180000));
      final transaction = marchPurchase();
      rows.add(transaction);

      await actions()
          .assignEnvelope(transaction, augustGroceriesId)
          .then<void>((_) {}, onError: (Object _) {});

      // Not 205,000. Re-deriving a closed period's spend moves a number the
      // rollover arithmetic has already paid out as real money.
      expect(envelopes.spentOf(augustGroceriesId), Money.egp(180000));
      expect(rows.single.envelopeId, isNull);
    });

    test('the envelope of the row\'s own period is accepted', () async {
      build(periods: [march, august]);
      final transaction = marchPurchase();
      rows.add(transaction);

      final updated =
          await actions().assignEnvelope(transaction, marchGroceriesId);

      // The rule refuses a wrong period, not categorization. Without this the
      // check would be indistinguishable from switching the feature off.
      expect(updated.envelopeId, marchGroceriesId);
      expect(updated.status, TransactionStatus.confirmed);
      expect(envelopes.spentOf(marchGroceriesId), Money.egp(25000));
    });

    test('clearing an envelope is never refused', () async {
      build(periods: [march, august]);
      final transaction =
          row(minor: 25000, on: inMarch, envelopeId: marchGroceriesId);
      rows.add(transaction);

      final updated = await actions().assignEnvelope(transaction, null);

      expect(updated.envelopeId, isNull);
    });

    test('an envelope whose period cannot be read is allowed through',
        () async {
      build(periods: [march, august]);
      final transaction = marchPurchase();
      rows.add(transaction);

      final updated = await actions().assignEnvelope(transaction, orphanId);

      // The check can only refuse what it can prove wrong. Blocking on a failed
      // lookup would leave the user unable to categorize anything at all, with
      // nothing on screen to say why - and it is the same answer the summation
      // side gives a period it cannot resolve.
      expect(updated.envelopeId, orphanId);
    });

    test('a manually entered expense is held to the same rule', () async {
      build(periods: [march, august]);

      await expectLater(
        actions().addExpense(
          amount: Money.egp(25000),
          merchant: 'Corner shop',
          date: inMarch,
          envelopeId: augustGroceriesId,
        ),
        throwsArgumentError,
      );
      // Refused before anything was written. The form's date picker goes back
      // five years, so this is a pairing the user can reach by hand.
      expect(rows.all, isEmpty);
    });

    test('and accepted when the date and the envelope agree', () async {
      build(periods: [march, august]);

      final created = await actions().addExpense(
        amount: Money.egp(25000),
        merchant: 'Corner shop',
        date: inMarch,
        envelopeId: marchGroceriesId,
      );

      expect(created.envelopeId, marchGroceriesId);
      expect(rows.all, hasLength(1));
    });
  });

  // ---------------------------------------------------------------------------
  group('matchEnvelopeInPeriod', () {
    test('matches on name regardless of case and surrounding space', () {
      final source = envelope(id: marchGroceriesId, periodId: march.id);
      final target = envelope(
        id: augustGroceriesId,
        periodId: august.id,
        name: '  groceries ',
      );

      expect(matchEnvelopeInPeriod(source, [target]), target);
    });

    test('answers null rather than guessing at a renamed envelope', () {
      final source = envelope(id: marchGroceriesId, periodId: march.id);
      final target = envelope(
        id: augustGroceriesId,
        periodId: august.id,
        name: 'Food',
      );

      // The known limitation, pinned rather than papered over: envelopes carry
      // no identity that survives a cycle, so a rename breaks the link. A fuzzy
      // match would move money on a guess.
      expect(matchEnvelopeInPeriod(source, [target]), isNull);
    });
  });
}

/// Stand-in for the accounts table, counting whole-table reads.
class _FakeAccounts implements AccountRepository {
  _FakeAccounts(List<Account> accounts) : _accounts = [...accounts];

  List<Account> _accounts;

  int getAllCalls = 0;

  @override
  Future<List<Account>> getAll() async {
    getAllCalls++;
    return List<Account>.of(_accounts);
  }

  @override
  Future<List<Account>> getActive() async => List<Account>.of(_accounts);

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

/// Stand-in for the transactions table, filtered the way the SQL filters.
class _FakeTransactions implements TransactionRepository {
  _FakeTransactions(List<Transaction> rows) : _rows = [...rows];

  final List<Transaction> _rows;

  List<Transaction> get all => List<Transaction>.of(_rows);

  Transaction get single => _rows.single;

  void add(Transaction transaction) => _rows.add(transaction);

  @override
  Future<Transaction> create(Transaction transaction) async {
    _rows.add(transaction);
    return transaction;
  }

  @override
  Future<Transaction> update(Transaction transaction) async {
    final index = _rows.indexWhere((row) => row.id == transaction.id);
    if (index >= 0) _rows[index] = transaction;
    return transaction;
  }

  @override
  Future<List<Transaction>> getByEnvelope(EnvelopeId id) async =>
      _rows.where((tx) => tx.envelopeId == id).toList();

  @override
  Future<Transaction?> findByHash(String hash) async {
    for (final row in _rows) {
      if (row.sourceReferenceHash == hash) return row;
    }
    return null;
  }

  @override
  Future<Transaction?> latestWithReportedBalance(AccountId id) async => null;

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

/// Stand-in for the envelopes table, counting the two reads whose cost this
/// change could have multiplied.
class _FakeEnvelopes implements EnvelopeRepository {
  _FakeEnvelopes(List<Envelope> envelopes)
      : _envelopes = {for (final e in envelopes) e.id: e};

  final Map<EnvelopeId, Envelope> _envelopes;
  final Map<EnvelopeId, int> _levels = {};

  /// How many times a period's envelopes have been listed.
  int periodReads = 0;

  /// How many single-envelope lookups have been made.
  int getByIdCalls = 0;

  Money spentOf(EnvelopeId id) => _envelopes[id]!.spentAmount;

  @override
  Future<Envelope?> getById(EnvelopeId id) async {
    getByIdCalls++;
    return _envelopes[id];
  }

  @override
  Future<List<Envelope>> getByBudgetPeriod(BudgetPeriodId id) async =>
      _envelopes.values.where((e) => e.budgetPeriodId == id).toList();

  @override
  Future<List<Envelope>> getActiveByBudgetPeriod(BudgetPeriodId id) async {
    periodReads++;
    return _envelopes.values
        .where((e) => e.budgetPeriodId == id && !e.isArchived)
        .toList();
  }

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

/// A merchant rules table holding exactly what a test put in it.
class _FakeRules implements MerchantRuleRepository {
  _FakeRules(this._rules);

  final List<MerchantRule> _rules;

  @override
  Future<List<MerchantRule>> getActive() async => _rules;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}
