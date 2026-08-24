import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/services/budget/account_balance_sync.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/entities/transaction.dart';
import 'package:spendora/domain/enums/account_class.dart';
import 'package:spendora/domain/enums/account_type.dart';
import 'package:spendora/domain/enums/currency.dart';
import 'package:spendora/domain/enums/transaction_source.dart';
import 'package:spendora/domain/enums/transaction_status.dart';
import 'package:spendora/domain/enums/transaction_type.dart';
import 'package:spendora/domain/repositories/account_repository.dart';
import 'package:spendora/domain/repositories/transaction_repository.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';

/// The arithmetic behind the balance the user reads on Home, and the service
/// that stores it.
///
/// **What these tests prove:** that money entered or imported against an
/// account actually moves its balance, that a balance the bank quoted still
/// wins for everything up to the moment it quoted it, and that the two rules
/// compose rather than fight. Before this existed an account's balance was
/// written once at creation and then only ever replaced wholesale by a quoted
/// figure, so a purchase, a salary typed by hand, or an import from a bank that
/// quotes no balance all left it exactly where it was.
///
/// **What they do not prove:** that the SQL feeding the derivation returns the
/// right rows. There is no database in this suite - `sqflite_sqlcipher` cannot
/// open an encrypted one in the Flutter test runner - so the query is stood in
/// for by a list. `transaction_repository_sql_test.dart` pins its text; only an
/// in-memory database target would run it.
const _bankId = AccountId('acc-bank');
const _cashId = AccountId('acc-cash');

final _createdAt = DateTime(2026, 8, 1);

Account _account({
  required AccountId id,
  required int openingMinor,
  int? currentMinor,
  Currency currency = Currency.egp,
  DateTime? openingDate,
  AccountType type = AccountType.bank,
  AccountClass accountClass = AccountClass.asset,
  int? limitMinor,
}) {
  return Account(
    id: id,
    name: id.value,
    type: type,
    accountClass: accountClass,
    creditLimit:
        limitMinor == null ? null : Money.fromMinor(limitMinor, currency),
    // Defaults to the opening balance, which is what `Account.create` does for
    // an account nothing has happened to yet.
    currentBalance: Money.fromMinor(currentMinor ?? openingMinor, currency),
    openingBalance: Money.fromMinor(openingMinor, currency),
    // Null by default, which is what every account created before v8 has on
    // record and what the derivation must keep treating as "apply everything".
    openingBalanceDate: openingDate,
    currency: currency,
    createdAt: _createdAt,
    updatedAt: _createdAt,
  );
}

/// A credit card, opened already owing [owingMinor].
///
/// The opening balance is *negated* here, which is the whole convention under
/// test: a liability holds negative money, so owing E25,000 opens at
/// -2,500,000. [type] and [accountClass] stay independently settable through
/// [_account], so nothing below passes merely because credit cards happen to
/// be the one type that defaults to a liability.
Account _creditCard({
  required AccountId id,
  required int owingMinor,
  int? limitMinor,
}) {
  return _account(
    id: id,
    openingMinor: -owingMinor,
    type: AccountType.creditCard,
    accountClass: AccountClass.liability,
    limitMinor: limitMinor,
  );
}

var _sequence = 0;

Transaction _tx({
  required TransactionType type,
  required int amountMinor,
  required DateTime date,
  AccountId accountId = _bankId,
  AccountId? transferTo,
  int? reportedBalanceMinor,
  TransactionStatus status = TransactionStatus.confirmed,
}) {
  return Transaction(
    id: TransactionId('tx-${_sequence++}'),
    accountId: accountId,
    transactionType: type,
    amount: Money.egp(amountMinor),
    transactionDate: date,
    source: TransactionSource.androidSms,
    status: status,
    transferToAccountId: transferTo,
    reportedBalance: reportedBalanceMinor == null
        ? null
        : Money.egp(reportedBalanceMinor),
    createdAt: date,
    updatedAt: date,
  );
}

/// Stand-in for the accounts table: [updateBalance] writes, so a test can see
/// what the service decided rather than only that it decided something.
class _FakeAccountRepository implements AccountRepository {
  _FakeAccountRepository(this.accounts);

  List<Account> accounts;

  /// Every (id, balance) pair written, in order. A no-op write is a stream
  /// emission to every account listener, so "did not write" is worth asserting.
  final List<(String, int)> writes = <(String, int)>[];

  @override
  Future<List<Account>> getAll() async => List<Account>.of(accounts);

  @override
  Future<Account?> getById(AccountId id) async {
    for (final account in accounts) {
      if (account.id == id) return account;
    }
    return null;
  }

  @override
  Future<void> updateBalance(AccountId id, Money newBalance) async {
    writes.add((id.value, newBalance.minorUnits));
    accounts = [
      for (final account in accounts)
        if (account.id == id)
          account.copyWith(currentBalance: newBalance)
        else
          account,
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

/// Stand-in for the one query the derivation reads, applying the same filter
/// the real SQL does: rows on the account, plus rows that name it as a transfer
/// destination.
class _FakeTransactionRepository implements TransactionRepository {
  _FakeTransactionRepository(this.transactions);

  final List<Transaction> transactions;

  @override
  Future<List<Transaction>> getAffectingAccount(AccountId accountId) async {
    return transactions
        .where((tx) =>
            tx.accountId == accountId || tx.transferToAccountId == accountId)
        .toList();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

void main() {
  setUp(() => _sequence = 0);

  group('deriveAccountBalance with no balance ever quoted', () {
    test('an account with no transactions holds its opening balance', () {
      final balance = deriveAccountBalance(
        account: _account(id: _bankId, openingMinor: 2000000),
        transactions: const [],
      );

      expect(balance, Money.egp(2000000));
    });

    test('a purchase comes off the opening balance', () {
      // The defect the whole change exists for: this used to be invisible
      // unless the message happened to quote a balance.
      final balance = deriveAccountBalance(
        account: _account(id: _bankId, openingMinor: 2000000),
        transactions: [
          _tx(
            type: TransactionType.purchase,
            amountMinor: 25050,
            date: DateTime(2026, 8, 10),
          ),
        ],
      );

      expect(balance, Money.egp(1974950));
    });

    test('income is added', () {
      final balance = deriveAccountBalance(
        account: _account(id: _bankId, openingMinor: 0),
        transactions: [
          _tx(
            type: TransactionType.income,
            amountMinor: 2000000,
            date: DateTime(2026, 8, 26),
          ),
        ],
      );

      expect(balance, Money.egp(2000000));
    });

    test('a salary and a month of spending net out', () {
      final balance = deriveAccountBalance(
        account: _account(id: _bankId, openingMinor: 0),
        transactions: [
          _tx(
            type: TransactionType.income,
            amountMinor: 2000000,
            date: DateTime(2026, 8, 26),
          ),
          _tx(
            type: TransactionType.purchase,
            amountMinor: 300000,
            date: DateTime(2026, 8, 27),
          ),
          _tx(
            type: TransactionType.bankFee,
            amountMinor: 5000,
            date: DateTime(2026, 8, 28),
          ),
          _tx(
            type: TransactionType.refund,
            amountMinor: 50000,
            date: DateTime(2026, 8, 29),
          ),
        ],
      );

      // 20,000 in, 3,000 and 50 out, 500 back.
      expect(balance, Money.egp(1745000));
    });

    test('a transaction the user ignored is left out', () {
      // Matches `EnvelopeSpendSync` and the reconciliation query: the user has
      // said that row is not theirs, so it is not evidence about their money.
      final balance = deriveAccountBalance(
        account: _account(id: _bankId, openingMinor: 100000),
        transactions: [
          _tx(
            type: TransactionType.purchase,
            amountMinor: 40000,
            date: DateTime(2026, 8, 10),
            status: TransactionStatus.ignored,
          ),
        ],
      );

      expect(balance, Money.egp(100000));
    });

    test('a transaction awaiting review still counts', () {
      // An imported charge is money that has already left the account. Only
      // the envelope it belongs to is in question, and holding the balance back
      // until it is categorised would show money the user no longer has.
      final balance = deriveAccountBalance(
        account: _account(id: _bankId, openingMinor: 100000),
        transactions: [
          _tx(
            type: TransactionType.purchase,
            amountMinor: 40000,
            date: DateTime(2026, 8, 10),
            status: TransactionStatus.needsReview,
          ),
        ],
      );

      expect(balance, Money.egp(60000));
    });
  });

  group('deriveAccountBalance anchored on a quoted balance', () {
    test('a quoted balance beats the opening balance and the rows before it',
        () {
      // The bank is the authority for everything up to the moment it spoke:
      // whatever this app missed before then is already in the quoted figure.
      final balance = deriveAccountBalance(
        account: _account(id: _bankId, openingMinor: 9900000),
        transactions: [
          _tx(
            type: TransactionType.purchase,
            amountMinor: 111111,
            date: DateTime(2026, 8, 5),
          ),
          _tx(
            type: TransactionType.purchase,
            amountMinor: 25000,
            date: DateTime(2026, 8, 10),
            reportedBalanceMinor: 450000,
          ),
        ],
      );

      expect(balance, Money.egp(450000));
    });

    test('movements after the quoted balance are applied on top of it', () {
      final balance = deriveAccountBalance(
        account: _account(id: _bankId, openingMinor: 0),
        transactions: [
          _tx(
            type: TransactionType.purchase,
            amountMinor: 25000,
            date: DateTime(2026, 8, 10),
            reportedBalanceMinor: 450000,
          ),
          // A hand-typed expense, or an import from a message quoting no
          // balance. Either way it happened after the bank last spoke.
          _tx(
            type: TransactionType.cashExpense,
            amountMinor: 50000,
            date: DateTime(2026, 8, 11),
          ),
        ],
      );

      expect(balance, Money.egp(400000));
    });

    test('the newest quoted balance wins, whatever order the rows arrive in',
        () {
      final rows = [
        _tx(
          type: TransactionType.purchase,
          amountMinor: 10000,
          date: DateTime(2026, 8, 19),
          reportedBalanceMinor: 450000,
        ),
        _tx(
          type: TransactionType.purchase,
          amountMinor: 10000,
          date: DateTime(2026, 8, 15),
          reportedBalanceMinor: 900000,
        ),
      ];

      final account = _account(id: _bankId, openingMinor: 0);
      expect(
        deriveAccountBalance(account: account, transactions: rows),
        Money.egp(450000),
      );
      expect(
        deriveAccountBalance(
          account: account,
          transactions: rows.reversed.toList(),
        ),
        Money.egp(450000),
      );
    });

    test('an ignored row is not an anchor', () {
      final balance = deriveAccountBalance(
        account: _account(id: _bankId, openingMinor: 700000),
        transactions: [
          _tx(
            type: TransactionType.purchase,
            amountMinor: 10000,
            date: DateTime(2026, 8, 19),
            reportedBalanceMinor: 450000,
            status: TransactionStatus.ignored,
          ),
        ],
      );

      expect(balance, Money.egp(700000));
    });

    test('a row sharing the anchor timestamp is treated as already counted',
        () {
      // Bank SMS timestamps are minute-precision, so ties are real. Counting a
      // tie on top of the quoted figure would overstate the balance until the
      // next quote arrived; skipping it understates it and is corrected by that
      // same next quote.
      final balance = deriveAccountBalance(
        account: _account(id: _bankId, openingMinor: 0),
        transactions: [
          _tx(
            type: TransactionType.purchase,
            amountMinor: 10000,
            date: DateTime(2026, 8, 19, 10),
            reportedBalanceMinor: 450000,
          ),
          _tx(
            type: TransactionType.purchase,
            amountMinor: 30000,
            date: DateTime(2026, 8, 19, 10),
          ),
        ],
      );

      expect(balance, Money.egp(450000));
    });

    test('a balance quoted on another account is not this account\'s anchor',
        () {
      // The row belongs to the bank account and quotes the bank's balance. To
      // the cash account it is only money arriving, and adopting the quote
      // would hand the cash account the bank's balance.
      final balance = deriveAccountBalance(
        account: _account(id: _cashId, openingMinor: 20000),
        transactions: [
          _tx(
            type: TransactionType.atmWithdrawal,
            amountMinor: 100000,
            date: DateTime(2026, 8, 19),
            accountId: _bankId,
            transferTo: _cashId,
            reportedBalanceMinor: 4500000,
          ),
        ],
      );

      expect(balance, Money.egp(120000));
    });
  });

  group('deriveAccountBalance when the bank quotes a balance on a card', () {
    // C1. `_newestReportedBalance` filtered on account id and currency and
    // never asked what *class* the account was, so any row on a credit card
    // carrying a `reportedBalance` was adopted wholesale under the asset sign
    // convention. A card owing 2,500,000 took the quoted +450,000 as its
    // balance, `outstandingBalance` clamped the debt to zero, `availableCredit`
    // reported the entire limit, and because the anchor overrides everything
    // before it nothing later recovered. Silent, and wrong by the whole debt.
    const cardId = AccountId('acc-card');

    test('the quoted balance is refused and the debt survives', () {
      final card = _creditCard(id: cardId, owingMinor: 2500000);
      final balance = deriveAccountBalance(
        account: card,
        transactions: [
          _tx(
            type: TransactionType.purchase,
            amountMinor: 50000,
            date: DateTime(2026, 8, 19),
            accountId: cardId,
            // The bank said "balance". On a card that word names at least
            // three different figures - outstanding, available headroom, or a
            // wallet product's own money - and the message says which nowhere,
            // so it anchors nothing.
            reportedBalanceMinor: 450000,
          ),
        ],
      );

      // Opening -2,500,000, less the 50,000 charged: still debt, and now more
      // of it. Adopting the anchor reads +450,000.
      expect(balance, Money.egp(-2550000));
      expect(balance, isNot(Money.egp(450000)),
          reason: 'the quoted figure is asset-signed and this account is not '
              'an asset');
    });

    test('and the projections the user reads stay honest', () {
      // The figures the defect actually surfaced in. `outstandingBalance` is
      // `max(0, -balance)`, so a positive balance does not shrink the debt, it
      // erases it - and `availableCredit` then offers the whole limit.
      final card = _creditCard(
        id: cardId,
        owingMinor: 2500000,
        limitMinor: 5000000,
      );
      final settled = card.copyWith(
        currentBalance: deriveAccountBalance(
          account: card,
          transactions: [
            _tx(
              type: TransactionType.purchase,
              amountMinor: 50000,
              date: DateTime(2026, 8, 19),
              accountId: cardId,
              reportedBalanceMinor: 450000,
            ),
          ],
        ),
      );

      expect(settled.outstandingBalance, Money.egp(2550000),
          reason: 'anchoring on the quote clamps this to zero');
      expect(settled.availableCredit, Money.egp(2450000),
          reason: 'anchoring on the quote reports the full 5,000,000 limit');
    });

    test('the movements are still applied - only the anchor is refused', () {
      // Refusing the anchor must not also drop the row. The charge is real
      // money owed whatever its message quoted alongside it.
      final withQuote = deriveAccountBalance(
        account: _creditCard(id: cardId, owingMinor: 0),
        transactions: [
          _tx(
            type: TransactionType.purchase,
            amountMinor: 50000,
            date: DateTime(2026, 8, 19),
            accountId: cardId,
            reportedBalanceMinor: 450000,
          ),
        ],
      );
      final withoutQuote = deriveAccountBalance(
        account: _creditCard(id: cardId, owingMinor: 0),
        transactions: [
          _tx(
            type: TransactionType.purchase,
            amountMinor: 50000,
            date: DateTime(2026, 8, 19),
            accountId: cardId,
          ),
        ],
      );

      expect(withQuote, Money.egp(-50000));
      expect(withQuote, withoutQuote,
          reason: 'a quoted balance on a card changes nothing at all, rather '
              'than changing the balance');
    });

    test('a newer quote does not resurrect the rule', () {
      // The anchor is normally "newest wins". On a liability there is no
      // newest, because there is no anchor: three quoted rows and the sum
      // still runs from the opening balance through every one of them.
      final balance = deriveAccountBalance(
        account: _creditCard(id: cardId, owingMinor: 100000),
        transactions: [
          _tx(
            type: TransactionType.purchase,
            amountMinor: 10000,
            date: DateTime(2026, 8, 10),
            accountId: cardId,
            reportedBalanceMinor: 100000,
          ),
          _tx(
            type: TransactionType.purchase,
            amountMinor: 20000,
            date: DateTime(2026, 8, 20),
            accountId: cardId,
            reportedBalanceMinor: 900000,
          ),
          _tx(
            type: TransactionType.purchase,
            amountMinor: 30000,
            date: DateTime(2026, 8, 25),
            accountId: cardId,
            reportedBalanceMinor: 800000,
          ),
        ],
      );

      expect(balance, Money.egp(-160000));
    });

    test(
        'an asset account is still anchored, so the guard is a class rule and '
        'not a switch', () {
      // The control. Same shape of ledger, same quoted figure; the only
      // difference is the class, and the anchor is honoured here. A guard that
      // simply stopped anchoring would pass every test above and fail this.
      final balance = deriveAccountBalance(
        account: _account(id: _bankId, openingMinor: 2500000),
        transactions: [
          _tx(
            type: TransactionType.purchase,
            amountMinor: 50000,
            date: DateTime(2026, 8, 19),
            reportedBalanceMinor: 450000,
          ),
        ],
      );

      expect(balance, Money.egp(450000));
    });

    test('the debt reaches the account row through the service too', () async {
      // Through `AccountBalanceSync.sync` rather than the bare derivation, so
      // the figure asserted is the one that would be written to
      // `accounts.current_balance_minor` and read by Home.
      final card = _creditCard(id: cardId, owingMinor: 2500000);
      final accounts = _FakeAccountRepository([card]);
      final sync = AccountBalanceSync(
        accountRepository: accounts,
        transactionRepository: _FakeTransactionRepository([
          _tx(
            type: TransactionType.purchase,
            amountMinor: 50000,
            date: DateTime(2026, 8, 19),
            accountId: cardId,
            reportedBalanceMinor: 450000,
          ),
        ]),
      );

      await sync.sync(cardId);

      expect(accounts.writes, [('acc-card', -2550000)]);
    });
  });

  group('deriveAccountBalance from an opening balance with a date', () {
    test('a transaction before the opening date is not applied', () {
      // The user typed what the account held on 24 August. A purchase from
      // July is already inside that figure; applying it would double-count -
      // the case they hit the moment a backfill scan reads months of old SMS.
      final balance = deriveAccountBalance(
        account: _account(
          id: _bankId,
          openingMinor: 1850000,
          openingDate: DateTime(2026, 8, 24),
        ),
        transactions: [
          _tx(
            type: TransactionType.purchase,
            amountMinor: 50000,
            date: DateTime(2026, 7, 10),
          ),
        ],
      );

      expect(balance, Money.egp(1850000));
    });

    test('a transaction after the opening date is applied', () {
      final balance = deriveAccountBalance(
        account: _account(
          id: _bankId,
          openingMinor: 1850000,
          openingDate: DateTime(2026, 8, 24),
        ),
        transactions: [
          _tx(
            type: TransactionType.purchase,
            amountMinor: 50000,
            date: DateTime(2026, 8, 25),
          ),
        ],
      );

      expect(balance, Money.egp(1800000));
    });

    test('a transaction exactly on the opening date is applied', () {
      // The opposite of the anchor's tie rule, deliberately. `Account`'s own
      // wording is that only transactions *before* the date are inside the
      // figure, and the two dates are different kinds of thing: an anchor is an
      // event with a minute-precision timestamp, so a row sharing it is
      // plausibly the very movement the quote already reflects, whereas an
      // opening date is a day off a date picker - midnight - so a row landing
      // on it exactly is not a second sighting of anything.
      //
      // Not a reason, though it reads like one: that a skipped row is the safer
      // error because nothing ever revisits the opening balance. It is not.
      // `deriveAccountBalance` recomputes the whole total from the rows on
      // every call, so what repairs a derivation error is a later quoted
      // balance - and an anchor overwrites the running total wholesale,
      // repairing a wrongly applied row exactly as completely as a wrongly
      // skipped one. Absent a later quote both persist. The consideration is
      // symmetric and picks no side; the assertion below rests on the two
      // arguments above, which do hold.
      final balance = deriveAccountBalance(
        account: _account(
          id: _bankId,
          openingMinor: 1850000,
          openingDate: DateTime(2026, 8, 24),
        ),
        transactions: [
          _tx(
            type: TransactionType.purchase,
            amountMinor: 50000,
            date: DateTime(2026, 8, 24),
          ),
        ],
      );

      expect(balance, Money.egp(1800000));
    });

    test('a null opening date applies everything, as it did before v8', () {
      // Every account on record before the column existed has null here, and
      // upgrading must not move a balance the user already trusts.
      final balance = deriveAccountBalance(
        account: _account(id: _bankId, openingMinor: 1850000),
        transactions: [
          _tx(
            type: TransactionType.purchase,
            amountMinor: 50000,
            date: DateTime(2020, 1, 1),
          ),
        ],
      );

      expect(balance, Money.egp(1800000));
    });

    test('an anchor still overrides the opening date', () {
      // A balance the bank actually quoted beats the user's typed figure, and
      // beats the date guard with it: the quote is authoritative as of its own
      // timestamp regardless of when the account was opened in the app.
      final balance = deriveAccountBalance(
        account: _account(
          id: _bankId,
          openingMinor: 1850000,
          openingDate: DateTime(2026, 8, 24),
        ),
        transactions: [
          _tx(
            type: TransactionType.purchase,
            amountMinor: 10000,
            date: DateTime(2026, 8, 26),
            reportedBalanceMinor: 900000,
          ),
        ],
      );

      expect(balance, Money.egp(900000));
    });

    test('a balance quoted before the opening date cannot become the anchor',
        () {
      // Why the date filter runs before the anchor is chosen. This row is a
      // stale figure from before the user told us what the account held; let
      // it anchor and it would replace the balance they just typed with a
      // month-old one - the worst outcome available, because the anchor
      // overrides everything before it.
      final balance = deriveAccountBalance(
        account: _account(
          id: _bankId,
          openingMinor: 1850000,
          openingDate: DateTime(2026, 8, 24),
        ),
        transactions: [
          _tx(
            type: TransactionType.purchase,
            amountMinor: 10000,
            date: DateTime(2026, 7, 10),
            reportedBalanceMinor: 300000,
          ),
        ],
      );

      expect(balance, Money.egp(1850000));
    });
  });

  group('deriveAccountBalance across a transfer', () {
    final withdrawal = _tx(
      type: TransactionType.atmWithdrawal,
      amountMinor: 100000,
      date: DateTime(2026, 8, 19),
      accountId: _bankId,
      transferTo: _cashId,
    );

    test('the money leaves the account it was withdrawn from', () {
      final balance = deriveAccountBalance(
        account: _account(id: _bankId, openingMinor: 500000),
        transactions: [withdrawal],
      );

      expect(balance, Money.egp(400000));
    });

    test('and arrives in the account it went to', () {
      // The half that would be lost by reading `getByAccount` alone: one row
      // exists, against the sending account, and the cash account can only find
      // it through `transfer_to_account_id`.
      final balance = deriveAccountBalance(
        account: _account(id: _cashId, openingMinor: 0),
        transactions: [withdrawal],
      );

      expect(balance, Money.egp(100000));
    });
  });

  group('AccountBalanceSync', () {
    test('stores the derived balance', () async {
      final accounts = _FakeAccountRepository([
        _account(id: _bankId, openingMinor: 2000000),
      ]);
      final sync = AccountBalanceSync(
        accountRepository: accounts,
        transactionRepository: _FakeTransactionRepository([
          _tx(
            type: TransactionType.purchase,
            amountMinor: 25050,
            date: DateTime(2026, 8, 10),
          ),
        ]),
      );

      await sync.sync(_bankId);

      expect(accounts.writes, [(_bankId.value, 1974950)]);
    });

    test('writes nothing when the balance has not moved', () async {
      // `updateBalance` wakes every account listener, and this runs after every
      // transaction on every account.
      final accounts = _FakeAccountRepository([
        _account(id: _bankId, openingMinor: 2000000),
      ]);
      final sync = AccountBalanceSync(
        accountRepository: accounts,
        transactionRepository: _FakeTransactionRepository(const []),
      );

      await sync.sync(_bankId);

      expect(accounts.writes, isEmpty);
    });

    test('an unknown account is a no-op, not a failure', () async {
      final accounts = _FakeAccountRepository(const []);
      final sync = AccountBalanceSync(
        accountRepository: accounts,
        transactionRepository: _FakeTransactionRepository(const []),
      );

      await sync.sync(const AccountId('gone'));

      expect(accounts.writes, isEmpty);
    });

    test('syncEvery moves both ends of a transfer in one call', () async {
      // Why the manual-entry paths call `syncEvery` rather than naming an
      // account: one row moves two of them, so a caller passing "the account
      // this transaction is on" would be right about one and wrong about the
      // other.
      final accounts = _FakeAccountRepository([
        _account(id: _bankId, openingMinor: 500000),
        _account(id: _cashId, openingMinor: 0),
      ]);
      final sync = AccountBalanceSync(
        accountRepository: accounts,
        transactionRepository: _FakeTransactionRepository([
          _tx(
            type: TransactionType.atmWithdrawal,
            amountMinor: 100000,
            date: DateTime(2026, 8, 19),
            accountId: _bankId,
            transferTo: _cashId,
          ),
        ]),
      );

      await sync.syncEvery();

      expect(accounts.writes, [
        (_bankId.value, 400000),
        (_cashId.value, 100000),
      ]);
    });
  });
}
