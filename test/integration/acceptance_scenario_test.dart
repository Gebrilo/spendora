/// The scenario this whole epic exists to satisfy, walked end to end.
///
/// **The claim under test.** Spendora used to treat a credit card as an
/// ordinary account, so a purchase on credit drove the card's balance negative
/// and that negative was folded into the user's cash. The fix made a card a
/// *liability* on the existing `accounts` table. The claim is that this design
/// needs **no special-case arithmetic**: paying a card off is a `transfer` from
/// an asset account to a liability account, and the derivation that was already
/// there handles both ends of it.
///
/// So this file contains no production code of its own and asserts against the
/// services as they already are. It passing is the evidence for the claim; it
/// failing would be evidence the design is wrong, not a test to be adjusted.
///
/// ```
/// CIB Current opening 55,000   CIB Credit limit 50,000, outstanding 0, available 50,000
///
/// 1. debit purchase  20,000  -> current 35,000
/// 2. debit purchase  35,000  -> current 0
/// 3. credit purchase  1,000  -> current 0, outstanding 1,000, available 49,000
///                               TOTAL SPENDING = 56,000
/// 4. salary         +55,000  -> current 55,000
/// 5. pay the card     1,000  -> current 54,000, outstanding 0, available 50,000
///                               TOTAL SPENDING = STILL 56,000
/// ```
///
/// The last figure is the one that matters. The payment moves money that was
/// already spent at step 3; counting it a second time reports a month of
/// spending that never happened. Every total spending figure below comes out of
/// `InsightsService.getSpendingSummary` - the path the Insights screen reads -
/// and never out of a sum written here, because a hand-rolled sum would prove
/// only that this file can add up.
///
/// ## How much of the real thing this runs
///
/// Everything above the repository plumbing. Real SQLite (`sqflite_common_ffi`,
/// in memory), the production DDL columns from `migrations.dart`, the
/// production `AccountModel` / `TransactionModel` / `EnvelopeModel` mappings,
/// the production `TransactionRepositoryImpl.affectingAccountSql`, and the
/// production `AccountBalanceSync`, `EnvelopeSpendSync`, `InsightsService`,
/// `deriveNetPosition` and `deriveUnallocatedMoney`. The write path mirrors
/// `TransactionActions._persist`: create the row, resync envelope spend, then
/// `AccountBalanceSync.syncEvery`.
///
/// What it does not run is the repository *classes*. `AccountRepositoryImpl`
/// and friends take a `DatabaseProvider`, whose constructor is private and
/// whose `openDatabase` comes from `sqflite_sqlcipher` - and that package's
/// `databaseFactory` is a getter with no setter, so it cannot be pointed at the
/// FFI factory. There is no seam to hand a test database through. The three
/// classes at the bottom of this file are therefore thin stand-ins that run the
/// same SQL against the same schema through the same models; substituting them
/// costs the stream plumbing and the query builder, and nothing the scenario
/// turns on. Opening that seam is a production change and is out of scope here.
///
/// Also not covered, deliberately: reconciliation. None of these transactions
/// quotes a bank balance, so `deriveAccountBalance` runs from the opening
/// balance every time rather than from an anchor. `account_balance_sync_test`
/// covers the anchor rules; mixing them in here would put a second mechanism
/// between the scenario and the figures it is pinning.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' hide Transaction;

import 'package:spendora/application/services/budget/account_balance_sync.dart';
import 'package:spendora/application/services/budget/envelope_spend_sync.dart';
import 'package:spendora/application/services/budget/net_position.dart';
import 'package:spendora/application/services/budget/unallocated_money.dart';
import 'package:spendora/application/services/insights/insights_service.dart';
import 'package:spendora/data/datasources/migrations.dart';
import 'package:spendora/data/models/account_model.dart';
import 'package:spendora/data/models/envelope_model.dart';
import 'package:spendora/data/models/transaction_model.dart';
import 'package:spendora/data/repositories/transaction_repository_impl.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/entities/envelope.dart';
import 'package:spendora/domain/entities/transaction.dart';
import 'package:spendora/domain/enums/account_class.dart';
import 'package:spendora/domain/enums/account_type.dart';
import 'package:spendora/domain/enums/currency.dart';
import 'package:spendora/domain/enums/rollover_mode.dart';
import 'package:spendora/domain/enums/transaction_source.dart';
import 'package:spendora/domain/enums/transaction_status.dart';
import 'package:spendora/domain/enums/transaction_type.dart';
import 'package:spendora/domain/repositories/account_repository.dart';
import 'package:spendora/domain/repositories/envelope_repository.dart';
import 'package:spendora/domain/repositories/transaction_repository.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';
import '../test_utils/fake_budget_periods.dart';

// ---------------------------------------------------------------------------
// The figures, in pounds, exactly as the scenario states them.
// ---------------------------------------------------------------------------

/// E£ [pounds] as `Money`. Every expectation below is written in the units the
/// scenario is written in, so a piastre-vs-pound slip cannot hide in one.
Money egp(int pounds) => Money.egp(pounds * 100);

const _currentId = AccountId('acc-cib-current');
const _cardId = AccountId('acc-cib-credit');
const _envelopeId = EnvelopeId('env-card-spending');
const _periodId = BudgetPeriodId('period-2026-08');

/// The day both accounts state their opening balance for. Transactions are
/// dated after it, so nothing in the scenario is swallowed by
/// `Account.openingBalanceDate`.
final _openedOn = DateTime(2026, 8, 1);

final _dayOf = <int, DateTime>{
  1: DateTime(2026, 8, 2, 10),
  2: DateTime(2026, 8, 3, 10),
  3: DateTime(2026, 8, 4, 10),
  4: DateTime(2026, 8, 5, 10),
  5: DateTime(2026, 8, 6, 10),
};

final _reportFrom = DateTime(2026, 8, 1);
final _reportTo = DateTime(2026, 8, 31, 23, 59, 59);

// ---------------------------------------------------------------------------
// Schema
// ---------------------------------------------------------------------------

/// The four tables the scenario touches, at v8.
///
/// `DatabaseProvider._onCreate` is private, so this is a copy of the shape it
/// builds - but only of the parts it spells out inline. The v6 and v8 columns
/// are interpolated from the same `migrations.dart` constants that `_onCreate`
/// and the migration both use, which is where a drift would actually hurt:
/// `account_class` and `credit_limit_minor` are the two columns this whole
/// scenario rests on.
const _accountsTable = '''
CREATE TABLE accounts (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  type TEXT NOT NULL,
  institution TEXT,
  current_balance_minor INTEGER NOT NULL DEFAULT 0,
  currency TEXT NOT NULL DEFAULT 'EGP',
  masked_card_digits TEXT,
  is_active INTEGER NOT NULL DEFAULT 1,
  display_order INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  $openingBalanceColumn,
  $accountClassColumn,
  $creditLimitColumn,
  $openingBalanceDateColumn
)
''';

const _budgetPeriodsTable = '''
CREATE TABLE budget_periods (
  id TEXT PRIMARY KEY,
  start_date TEXT NOT NULL,
  end_date TEXT NOT NULL,
  name TEXT NOT NULL,
  is_current INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL
)
''';

const _envelopesTable = '''
CREATE TABLE envelopes (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  icon TEXT NOT NULL,
  color_token TEXT,
  budget_period_id TEXT NOT NULL,
  allocated_amount_minor INTEGER NOT NULL DEFAULT 0,
  spent_amount_minor INTEGER NOT NULL DEFAULT 0,
  currency TEXT NOT NULL DEFAULT 'EGP',
  rollover_mode TEXT NOT NULL DEFAULT 'positiveOnly',
  rollover_amount_minor INTEGER NOT NULL DEFAULT 0,
  is_archived INTEGER NOT NULL DEFAULT 0,
  display_order INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  last_alert_level INTEGER NOT NULL DEFAULT 0,
  kind TEXT NOT NULL DEFAULT 'spending',
  target_amount_minor INTEGER,
  FOREIGN KEY (budget_period_id) REFERENCES budget_periods(id)
)
''';

const _transactionsTable = '''
CREATE TABLE transactions (
  id TEXT PRIMARY KEY,
  account_id TEXT NOT NULL,
  envelope_id TEXT,
  transaction_type TEXT NOT NULL,
  amount_minor INTEGER NOT NULL,
  currency TEXT NOT NULL DEFAULT 'EGP',
  merchant_raw TEXT,
  merchant_normalized TEXT,
  transaction_date TEXT NOT NULL,
  source TEXT NOT NULL,
  source_reference_hash TEXT,
  confidence_score REAL NOT NULL DEFAULT 1.0,
  status TEXT NOT NULL DEFAULT 'confirmed',
  notes TEXT,
  transfer_to_account_id TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  $reportedBalanceColumn,
  $transferGroupColumn,
  FOREIGN KEY (account_id) REFERENCES accounts(id),
  FOREIGN KEY (envelope_id) REFERENCES envelopes(id),
  FOREIGN KEY (transfer_to_account_id) REFERENCES accounts(id)
)
''';

// ---------------------------------------------------------------------------
// The scenario
// ---------------------------------------------------------------------------

/// One user's books, on one database, driven through the real services.
class _Books {
  _Books({
    required this.db,
    required this.accounts,
    required this.transactions,
    required this.envelopes,
    required this.balanceSync,
    required this.spendSync,
    required this.insights,
  });

  final Database db;
  final AccountRepository accounts;
  final TransactionRepository transactions;
  final EnvelopeRepository envelopes;
  final AccountBalanceSync balanceSync;
  final EnvelopeSpendSync spendSync;
  final InsightsService insights;

  Future<Account> account(AccountId id) async => (await accounts.getById(id))!;

  Future<Account> get current => account(_currentId);

  Future<Account> get card => account(_cardId);

  Future<Envelope> get envelope async => (await envelopes.getById(_envelopeId))!;

  /// The Insights screen's own expense total for the whole month.
  Future<Money> get totalSpending async {
    final summary = await insights.getSpendingSummary(
      startDate: _reportFrom,
      endDate: _reportTo,
    );
    return summary.totalExpenses;
  }

  /// The dashboard's headline figures. Non-null: there is an EGP account.
  Future<NetPosition> get position async =>
      deriveNetPosition(activeAccounts: await accounts.getActive())!;

  /// Home's *Left to budget*. Non-null: there is an EGP asset account.
  Future<Money> get unallocated async => deriveUnallocatedMoney(
        activeAccounts: await accounts.getActive(),
        periodEnvelopes: await envelopes.getActiveByBudgetPeriod(_periodId),
      )!;

  /// Records a transaction the way `TransactionActions._persist` does: write the
  /// row, resync envelope spend, then resync every account balance.
  ///
  /// Every envelope is resynced on every write rather than only the one the row
  /// names. That is stricter than production, and deliberately so: it means a
  /// card payment that somehow reached the envelope arithmetic would show up at
  /// step 5 rather than being invisible because nobody asked.
  Future<void> record(Transaction transaction) async {
    await transactions.create(transaction);
    await spendSync.syncAll(const [_envelopeId]);
    await balanceSync.syncEvery();
  }

  /// Runs the scenario as far as [step], inclusive. Step 0 is the opening
  /// position.
  Future<void> runTo(int step) async {
    if (step >= 1) {
      await record(_purchase(
        id: 'tx-1-debit-purchase',
        accountId: _currentId,
        amount: egp(20000),
        date: _dayOf[1]!,
        merchant: 'Carrefour',
      ));
    }
    if (step >= 2) {
      await record(_purchase(
        id: 'tx-2-debit-purchase',
        accountId: _currentId,
        amount: egp(35000),
        date: _dayOf[2]!,
        merchant: 'B.Tech',
      ));
    }
    if (step >= 3) {
      await record(_purchase(
        id: 'tx-3-credit-purchase',
        accountId: _cardId,
        amount: egp(1000),
        date: _dayOf[3]!,
        merchant: 'Amazon',
        envelopeId: _envelopeId,
      ));
    }
    if (step >= 4) {
      await record(Transaction(
        id: const TransactionId('tx-4-salary'),
        accountId: _currentId,
        transactionType: TransactionType.income,
        amount: egp(55000),
        merchantNormalized: 'Salary',
        transactionDate: _dayOf[4]!,
        source: TransactionSource.androidSms,
        status: TransactionStatus.confirmed,
        createdAt: _dayOf[4]!,
        updatedAt: _dayOf[4]!,
      ));
    }
    if (step >= 5) {
      // The whole design claim in one row: a payment is a transfer from an
      // asset account to a liability account. Built by the production factory
      // so the shape it produces - one row, from the sender's point of view,
      // with `transferToAccountId` naming the card - is the shape under test.
      final payment = Transaction.transfer(
        fromAccountId: _currentId,
        toAccountId: _cardId,
        amount: egp(1000),
        transactionDate: _dayOf[5]!,
      );
      await record(payment);
    }
  }
}

/// A purchase, with the id and timestamps pinned so failures name a step.
///
/// The raw constructor rather than `Transaction.expense` because steps 1 and 2
/// are uncategorised - which is the ordinary case for an imported charge - and
/// that factory requires an envelope.
Transaction _purchase({
  required String id,
  required AccountId accountId,
  required Money amount,
  required DateTime date,
  required String merchant,
  EnvelopeId? envelopeId,
}) {
  return Transaction(
    id: TransactionId(id),
    accountId: accountId,
    envelopeId: envelopeId,
    transactionType: TransactionType.purchase,
    amount: amount,
    merchantNormalized: merchant,
    transactionDate: date,
    source: TransactionSource.androidSms,
    status: TransactionStatus.confirmed,
    createdAt: date,
    updatedAt: date,
  );
}

/// Opens a database, builds the schema, and seeds the opening position.
///
/// `singleInstance: false` for the reason `user_preferences_round_trip_test`
/// gives: sqflite keys its cache on the path and every caller here passes the
/// same `inMemoryDatabasePath`, so with the default `true` the second test in
/// the file is handed the first one's database and fails with `table accounts
/// already exists`. The close is a teardown rather than a trailing `await`, so
/// it survives a failing `expect` and one regression reports as one failure.
Future<_Books> _openBooks() async {
  final db = await databaseFactoryFfi.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(singleInstance: false),
  );
  addTearDown(() async {
    if (db.isOpen) await db.close();
  });

  // On, as `DatabaseProvider._onOpen` sets it. The pragma is per-connection, so
  // without this line the foreign keys in the DDL above are decoration and a
  // transfer naming an account that does not exist would insert happily.
  await db.execute('PRAGMA foreign_keys = ON');

  await db.execute(_accountsTable);
  await db.execute(_budgetPeriodsTable);
  await db.execute(_envelopesTable);
  await db.execute(_transactionsTable);

  final accounts = _SqlAccountRepository(db);
  final transactions = _SqlTransactionRepository(db);
  final envelopes = _SqlEnvelopeRepository(db);

  await accounts.create(Account(
    id: _currentId,
    name: 'CIB Current',
    institution: 'CIB',
    type: AccountType.bank,
    accountClass: AccountClass.asset,
    currentBalance: egp(55000),
    openingBalance: egp(55000),
    openingBalanceDate: _openedOn,
    currency: Currency.egp,
    displayOrder: 0,
    createdAt: _openedOn,
    updatedAt: _openedOn,
  ));

  await accounts.create(Account(
    id: _cardId,
    name: 'CIB Credit Card',
    institution: 'CIB',
    type: AccountType.creditCard,
    accountClass: AccountClass.liability,
    // Nothing owed yet, so nothing signed either way.
    currentBalance: Money.zero(Currency.egp),
    openingBalance: Money.zero(Currency.egp),
    openingBalanceDate: _openedOn,
    creditLimit: egp(50000),
    currency: Currency.egp,
    displayOrder: 1,
    createdAt: _openedOn,
    updatedAt: _openedOn,
  ));

  await db.insert('budget_periods', {
    'id': _periodId.value,
    'start_date': _openedOn.toIso8601String(),
    'end_date': _reportTo.toIso8601String(),
    'name': 'August 2026',
    'is_current': 1,
    'created_at': _openedOn.toIso8601String(),
  });

  await envelopes.create(Envelope(
    id: _envelopeId,
    name: 'Card Spending',
    icon: 'credit_card',
    budgetPeriodId: _periodId,
    allocatedAmount: egp(1000),
    spentAmount: Money.zero(Currency.egp),
    rolloverMode: RolloverMode.none,
    rolloverAmount: Money.zero(Currency.egp),
    createdAt: _openedOn,
    updatedAt: _openedOn,
  ));

  return _Books(
    db: db,
    accounts: accounts,
    transactions: transactions,
    envelopes: envelopes,
    balanceSync: AccountBalanceSync(
      accountRepository: accounts,
      transactionRepository: transactions,
    ),
    spendSync: EnvelopeSpendSync(
      periodRepository: FakeBudgetPeriods.openEnded(),
      envelopeRepository: envelopes,
      transactionRepository: transactions,
      accountRepository: accounts,
    ),
    insights: InsightsService(
      transactionRepository: transactions,
      envelopeRepository: envelopes,
      accountRepository: accounts,
    ),
  );
}

/// The books at [step], set up fresh.
Future<_Books> _booksAt(int step) async {
  final books = await _openBooks();
  await books.runTo(step);
  return books;
}

void main() {
  sqfliteFfiInit();

  group('the opening position', () {
    test('55,000 in the bank, a card owing nothing with 50,000 to spend',
        () async {
      final books = await _booksAt(0);

      expect((await books.current).currentBalance, egp(55000));
      expect((await books.card).outstandingBalance, egp(0));
      expect((await books.card).availableCredit, egp(50000));
    });

    test('the card survives the round trip through SQLite as a liability',
        () async {
      // Not a restatement of the seed. `accounts.account_class` and
      // `credit_limit_minor` are read back through `AccountModel.fromMap`, and
      // every figure below depends on that mapping: a class that failed to
      // round-trip would put the card back in the cash pool, which is the
      // original bug, silently.
      final card = await (await _booksAt(0)).card;

      expect(card.accountClass, AccountClass.liability);
      expect(card.creditLimit, egp(50000));
    });
  });

  group('step 1 - a 20,000 debit purchase', () {
    test('leaves the current account holding 35,000', () async {
      final books = await _booksAt(1);

      expect((await books.current).currentBalance, egp(35000));
    });

    test('does not touch the card', () async {
      final books = await _booksAt(1);

      expect((await books.card).outstandingBalance, egp(0));
      expect((await books.card).availableCredit, egp(50000));
    });

    test('is 20,000 of spending', () async {
      expect(await (await _booksAt(1)).totalSpending, egp(20000));
    });
  });

  group('step 2 - a 35,000 debit purchase empties the account', () {
    test('leaves the current account at zero', () async {
      expect((await (await _booksAt(2)).current).currentBalance, egp(0));
    });

    test('does not touch the card', () async {
      final books = await _booksAt(2);

      expect((await books.card).outstandingBalance, egp(0));
      expect((await books.card).availableCredit, egp(50000));
    });

    test('is 55,000 of spending', () async {
      expect(await (await _booksAt(2)).totalSpending, egp(55000));
    });
  });

  group('step 3 - 1,000 goes on the card', () {
    test('the current account does not move, because nothing left the bank',
        () async {
      // The heart of the original bug. Before the liability class, this
      // purchase came out of the user's cash.
      expect((await (await _booksAt(3)).current).currentBalance, egp(0));
    });

    test('the card owes 1,000 and has 49,000 left', () async {
      final card = await (await _booksAt(3)).card;

      expect(card.outstandingBalance, egp(1000));
      expect(card.availableCredit, egp(49000));
    });

    test('the balance behind those two figures is negative 1,000', () async {
      // `outstandingBalance` is clamped at zero, so it alone cannot tell a card
      // owing nothing from a card whose balance never moved. This is the signed
      // figure the projections are projections of.
      expect((await (await _booksAt(3)).card).currentBalance, egp(-1000));
    });

    test('TOTAL SPENDING is 56,000', () async {
      expect(await (await _booksAt(3)).totalSpending, egp(56000));
    });
  });

  group('step 4 - the salary arrives', () {
    test('the current account is back to 55,000', () async {
      expect((await (await _booksAt(4)).current).currentBalance, egp(55000));
    });

    test('the card still owes 1,000', () async {
      final card = await (await _booksAt(4)).card;

      expect(card.outstandingBalance, egp(1000));
      expect(card.availableCredit, egp(49000));
    });

    test('income is not spending', () async {
      expect(await (await _booksAt(4)).totalSpending, egp(56000));
    });
  });

  group('step 5 - the card is paid off', () {
    test('the current account falls to 54,000', () async {
      expect((await (await _booksAt(5)).current).currentBalance, egp(54000));
    });

    test('the card owes nothing and its full limit is available again',
        () async {
      final card = await (await _booksAt(5)).card;

      expect(card.outstandingBalance, egp(0));
      expect(card.availableCredit, egp(50000));
      expect(card.currentBalance, egp(0));
    });

    test('TOTAL SPENDING is still 56,000, not 57,000', () async {
      // The figure this epic exists for. 57,000 here means the payment was
      // counted as spending on top of the purchase it settles, and the user is
      // shown a month of spending that never happened.
      final spending = await (await _booksAt(5)).totalSpending;

      expect(spending, egp(56000));
      expect(spending, isNot(egp(57000)));
    });

    test('the payment is one row, a transfer, from the bank to the card',
        () async {
      // No special-case arithmetic anywhere means no counterpart row either:
      // both ends come out of this single row, which is what
      // `affectingAccountSql` is for. A second row would credit the card twice.
      final books = await _booksAt(5);
      final rows = await books.db.query('transactions');
      final payment = rows.singleWhere(
        (row) => row['transaction_type'] == TransactionType.transfer.name,
      );

      expect(rows, hasLength(5));
      expect(payment['account_id'], _currentId.value);
      expect(payment['transfer_to_account_id'], _cardId.value);
      expect(payment['amount_minor'], egp(1000).minorUnits);
      // An envelope on a transfer is what would let the payment be counted as
      // spend a second time - see `TransactionActions.markAsTransfer`.
      expect(payment['envelope_id'], isNull);
    });

    test('settling the debt did not make the user poorer', () async {
      // The property that makes the net position worth reporting: paying a card
      // moves money between cash and debt without changing the difference.
      final before = await (await _booksAt(4)).position;
      final after = await (await _booksAt(5)).position;

      expect(before.netPosition, egp(54000));
      expect(after.netPosition, egp(54000));
    });
  });

  group("the card's balance never joins the user's cash", () {
    test('total cash is the bank alone at every step', () async {
      // Written as one table rather than five tests so that the *sequence* is
      // visible: the card goes 1,000 into debt at step 3 and comes back out at
      // step 5, and cash tracks the bank throughout either way.
      const expected = <int, int>{
        0: 55000,
        1: 35000,
        2: 0,
        3: 0,
        4: 55000,
        5: 54000,
      };

      for (final entry in expected.entries) {
        final position = await (await _booksAt(entry.key)).position;
        expect(
          position.totalCash,
          egp(entry.value),
          reason: 'total cash after step ${entry.key}',
        );
      }
    });

    test('at step 3 the 1,000 owed is debt, and is not subtracted from cash',
        () async {
      final position = await (await _booksAt(3)).position;

      expect(position.totalCash, egp(0));
      expect(position.totalCreditDebt, egp(1000));
      expect(position.netPosition, egp(-1000));
      // The shape of the old bug: the card's −1,000 folded into the cash pool.
      expect(position.totalCash, isNot(egp(-1000)));
    });

    test('Left to budget never sees the card, in either direction', () async {
      // Cash 0 and an envelope holding 1,000 allocated against 1,000 spent, so
      // the pool is exactly zero. Had the card been summed in it would read
      // −1,000; had its headroom been summed in it would read 49,000.
      final pool = await (await _booksAt(3)).unallocated;

      expect(pool, egp(0));
      expect(pool, isNot(egp(-1000)));
      expect(pool, isNot(egp(49000)));
    });

    test('and after the payment it is the bank balance less the envelope',
        () async {
      // 54,000 in the bank, an envelope with nothing left in it.
      expect(await (await _booksAt(5)).unallocated, egp(54000));
    });
  });

  group('available credit is reported, never added to the user\'s money', () {
    test('headroom is its own figure and is in no total beside it', () async {
      final position = await (await _booksAt(3)).position;

      expect(position.totalAvailableCredit, egp(49000));
      // Adding headroom to cash would make the user 49,000 richer for having
      // been offered a card, and net position would grow every time a bank
      // raised a limit.
      expect(position.totalCash, egp(0));
      expect(position.netPosition, egp(-1000));
      expect(position.netPosition, isNot(egp(48000)));
    });

    test('no total the user reads as their own money contains it', () async {
      for (final step in const [0, 3, 5]) {
        final books = await _booksAt(step);
        final position = await books.position;
        final headroom = position.totalAvailableCredit;

        expect(headroom.minorUnits, greaterThan(0),
            reason: 'the card has headroom at step $step, so this is a real '
                'check rather than a vacuous one');
        expect(position.totalCash, isNot(headroom),
            reason: 'total cash at step $step');
        expect(position.netPosition, isNot(position.totalCash + headroom),
            reason: 'net position at step $step');
        expect(await books.unallocated, isNot(headroom),
            reason: 'Left to budget at step $step');
      }
    });
  });

  group('the envelope is charged once, at purchase time', () {
    test('nothing is spent before the credit purchase', () async {
      expect((await (await _booksAt(2)).envelope).spentAmount, egp(0));
    });

    test('the credit purchase spends 1,000 of it', () async {
      final envelope = await (await _booksAt(3)).envelope;

      expect(envelope.spentAmount, egp(1000));
      expect(envelope.availableAmount, egp(0));
    });

    test('the card payment deducts nothing further', () async {
      // The other half of the double count. The purchase already spent the
      // envelope's 1,000 at step 3; charging the repayment to it as well would
      // report 2,000 spent out of a 1,000 budget and an envelope 1,000
      // overspent that never was.
      final envelope = await (await _booksAt(5)).envelope;

      expect(envelope.spentAmount, egp(1000));
      expect(envelope.spentAmount, isNot(egp(2000)));
      expect(envelope.availableAmount, egp(0));
    });

    test('the salary in between does not credit it either', () async {
      // A spending envelope is not a savings envelope: income landing in the
      // account is not a contribution to its budget.
      expect((await (await _booksAt(4)).envelope).spentAmount, egp(1000));
    });

    test('exactly one row is ever assigned to it', () async {
      final books = await _booksAt(5);
      final assigned = await books.transactions.getByEnvelope(_envelopeId);

      expect(assigned, hasLength(1));
      expect(assigned.single.id.value, 'tx-3-credit-purchase');
      expect(assigned.single.accountId, _cardId);
    });
  });
}

// ---------------------------------------------------------------------------
// Repository stand-ins
// ---------------------------------------------------------------------------
//
// Thin, and thin on purpose: each method runs the SQL the production repository
// runs, through the production model, against the schema above. `noSuchMethod`
// throws for everything the scenario does not reach, so a service quietly
// depending on a method nobody wired up fails loudly instead of reading empty.

class _SqlAccountRepository implements AccountRepository {
  _SqlAccountRepository(this._db);

  final Database _db;

  @override
  Future<List<Account>> getAll() async {
    final maps = await _db.query(
      'accounts',
      orderBy: 'display_order ASC, created_at ASC',
    );
    return maps.map((m) => AccountModel.fromMap(m).toEntity()).toList();
  }

  @override
  Future<List<Account>> getActive() async {
    final maps = await _db.query(
      'accounts',
      where: 'is_active = ?',
      whereArgs: [1],
      orderBy: 'display_order ASC, created_at ASC',
    );
    return maps.map((m) => AccountModel.fromMap(m).toEntity()).toList();
  }

  @override
  Future<Account?> getById(AccountId id) async {
    final maps = await _db.query(
      'accounts',
      where: 'id = ?',
      whereArgs: [id.value],
      limit: 1,
    );
    if (maps.isEmpty) return null;
    return AccountModel.fromMap(maps.first).toEntity();
  }

  @override
  Future<Account> create(Account account) async {
    await _db.insert('accounts', AccountModel.fromEntity(account).toMap());
    return account;
  }

  @override
  Future<void> updateBalance(AccountId id, Money newBalance) async {
    await _db.update(
      'accounts',
      {'current_balance_minor': newBalance.minorUnits},
      where: 'id = ?',
      whereArgs: [id.value],
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _SqlTransactionRepository implements TransactionRepository {
  _SqlTransactionRepository(this._db);

  final Database _db;

  @override
  Future<Transaction> create(Transaction transaction) async {
    await _db.insert(
      'transactions',
      TransactionModel.fromEntity(transaction).toMap(),
    );
    return transaction;
  }

  /// The production SQL, imported rather than retyped. The
  /// `OR transfer_to_account_id = ?` in it is what makes the card payment reach
  /// the card at all.
  @override
  Future<List<Transaction>> getAffectingAccount(AccountId accountId) async {
    final maps = await _db.rawQuery(
      TransactionRepositoryImpl.affectingAccountSql,
      [accountId.value, accountId.value],
    );
    return maps.map((m) => TransactionModel.fromMap(m).toEntity()).toList();
  }

  @override
  Future<List<Transaction>> getByDateRange(
    DateTime startDate,
    DateTime endDate,
  ) async {
    final maps = await _db.query(
      'transactions',
      where: 'transaction_date >= ? AND transaction_date <= ?',
      whereArgs: [startDate.toIso8601String(), endDate.toIso8601String()],
      orderBy: 'transaction_date DESC, created_at DESC',
    );
    return maps.map((m) => TransactionModel.fromMap(m).toEntity()).toList();
  }

  @override
  Future<List<Transaction>> getByEnvelope(EnvelopeId envelopeId) async {
    final maps = await _db.query(
      'transactions',
      where: 'envelope_id = ?',
      whereArgs: [envelopeId.value],
      orderBy: 'transaction_date DESC, created_at DESC',
    );
    return maps.map((m) => TransactionModel.fromMap(m).toEntity()).toList();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _SqlEnvelopeRepository implements EnvelopeRepository {
  _SqlEnvelopeRepository(this._db);

  final Database _db;

  @override
  Future<Envelope> create(Envelope envelope) async {
    await _db.insert('envelopes', EnvelopeModel.fromEntity(envelope).toMap());
    return envelope;
  }

  @override
  Future<Envelope?> getById(EnvelopeId id) async {
    final maps = await _db.query(
      'envelopes',
      where: 'id = ?',
      whereArgs: [id.value],
      limit: 1,
    );
    if (maps.isEmpty) return null;
    return EnvelopeModel.fromMap(maps.first).toEntity();
  }

  @override
  Future<List<Envelope>> getActiveByBudgetPeriod(BudgetPeriodId periodId) async {
    final maps = await _db.query(
      'envelopes',
      where: 'budget_period_id = ? AND is_archived = 0',
      whereArgs: [periodId.value],
      orderBy: 'display_order ASC',
    );
    return maps.map((m) => EnvelopeModel.fromMap(m).toEntity()).toList();
  }

  @override
  Future<List<Envelope>> getByBudgetPeriod(BudgetPeriodId periodId) async {
    final maps = await _db.query(
      'envelopes',
      where: 'budget_period_id = ?',
      whereArgs: [periodId.value],
      orderBy: 'display_order ASC',
    );
    return maps.map((m) => EnvelopeModel.fromMap(m).toEntity()).toList();
  }

  @override
  Future<void> updateSpentAmount(EnvelopeId id, Money amount) async {
    await _db.update(
      'envelopes',
      {'spent_amount_minor': amount.minorUnits},
      where: 'id = ?',
      whereArgs: [id.value],
    );
  }

  @override
  Future<int> getAlertLevel(EnvelopeId id) async {
    final rows = await _db.query(
      'envelopes',
      columns: ['last_alert_level'],
      where: 'id = ?',
      whereArgs: [id.value],
      limit: 1,
    );
    if (rows.isEmpty) return 0;
    return (rows.first['last_alert_level'] as num?)?.toInt() ?? 0;
  }

  @override
  Future<void> setAlertLevel(EnvelopeId id, int level) async {
    await _db.update(
      'envelopes',
      {'last_alert_level': level},
      where: 'id = ?',
      whereArgs: [id.value],
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}
