import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/services/budget/account_balance_sync.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/entities/transaction.dart';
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
}) {
  return Account(
    id: id,
    name: id.value,
    type: AccountType.bank,
    // Defaults to the opening balance, which is what `Account.create` does for
    // an account nothing has happened to yet.
    currentBalance: Money.fromMinor(currentMinor ?? openingMinor, currency),
    openingBalance: Money.fromMinor(openingMinor, currency),
    currency: currency,
    createdAt: _createdAt,
    updatedAt: _createdAt,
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
