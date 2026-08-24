import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/providers/account_actions.dart';
import 'package:spendora/application/providers/repository_providers.dart';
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

/// Correcting the opening figure of an account that never stated one.
///
/// **Why this operation exists.** An account created through the add sheet is
/// asked what it holds and has the answer dated at submission. An account that
/// existed before the v8 migration was asked nothing: its
/// `opening_balance_minor` is whatever `current_balance_minor` held when the
/// backfill ran and its `opening_balance_date` is NULL. On a credit card that
/// inherited number is the whole basis of the reported debt, because
/// `deriveAccountBalance` refuses to anchor a liability on a bank-quoted
/// balance, so nothing later in the sum can correct it. The only route before
/// this was delete-and-recreate, which destroys the account's transactions.
///
/// **What these tests prove.** That the correction writes *both* columns and
/// re-derives afterwards, that a card's debt is stored negative, and — the
/// point of keeping it separate at all — that the ordinary edit paths still
/// cannot reach the opening figure. `AccountActions.update` runs on every
/// rename and re-type; an opening balance reachable from there would move
/// silently, taking every balance derived since with it.
///
/// **What they do not prove.** That SQLite stores it. There is no database in
/// this suite; the columns are `AccountModel`'s business. What is checked here
/// instead is the route: the correction goes through
/// `AccountRepository.update`, which writes the whole row, and not through
/// `updateBalance`, which writes `current_balance_minor` alone and would leave
/// the whole operation a silent no-op.
const _cardId = AccountId('acc-card');
const _bankId = AccountId('acc-bank');

final _createdAt = DateTime(2026, 1, 5, 9, 30);

Account _card({
  int owingMinor = 2500000,
  int? currentMinor,
  DateTime? openingDate,
  int? limitMinor,
}) {
  return Account(
    id: _cardId,
    name: 'CIB Titanium',
    type: AccountType.creditCard,
    accountClass: AccountClass.liability,
    currentBalance: Money.egp(currentMinor ?? -owingMinor),
    openingBalance: Money.egp(-owingMinor),
    openingBalanceDate: openingDate,
    creditLimit: limitMinor == null ? null : Money.egp(limitMinor),
    currency: Currency.egp,
    createdAt: _createdAt,
    updatedAt: _createdAt,
  );
}

Account _bank({
  int holdingMinor = 5600000,
  int? currentMinor,
  DateTime? openingDate,
  Currency currency = Currency.egp,
}) {
  return Account(
    id: _bankId,
    name: 'CIB Current',
    type: AccountType.bank,
    accountClass: AccountClass.asset,
    currentBalance: Money.fromMinor(currentMinor ?? holdingMinor, currency),
    openingBalance: Money.fromMinor(holdingMinor, currency),
    openingBalanceDate: openingDate,
    currency: currency,
    createdAt: _createdAt,
    updatedAt: _createdAt,
  );
}

var _sequence = 0;

Transaction _tx({
  required int amountMinor,
  required DateTime date,
  AccountId accountId = _cardId,
  TransactionType type = TransactionType.purchase,
  int? reportedBalanceMinor,
}) {
  return Transaction(
    id: TransactionId('tx-${_sequence++}'),
    accountId: accountId,
    transactionType: type,
    amount: Money.egp(amountMinor),
    transactionDate: date,
    source: TransactionSource.androidSms,
    status: TransactionStatus.confirmed,
    reportedBalance: reportedBalanceMinor == null
        ? null
        : Money.egp(reportedBalanceMinor),
    createdAt: date,
    updatedAt: date,
  );
}

/// Records the two writes separately, because which one the restatement takes
/// is the whole question. `update` carries the entire row —
/// `opening_balance_minor` and `opening_balance_date` included — while
/// `updateBalance` carries `current_balance_minor` and nothing else.
class _FakeAccountRepository implements AccountRepository {
  _FakeAccountRepository(this.accounts);

  List<Account> accounts;

  /// Whole rows handed to [update], in order.
  final List<Account> updated = <Account>[];

  /// (id, balance) pairs handed to [updateBalance], in order.
  final List<(String, int)> balanceWrites = <(String, int)>[];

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
  Future<Account> update(Account account) async {
    updated.add(account);
    accounts = [
      for (final existing in accounts)
        if (existing.id == account.id) account else existing,
    ];
    return account;
  }

  @override
  Future<void> updateBalance(AccountId id, Money newBalance) async {
    balanceWrites.add((id.value, newBalance.minorUnits));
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

  late _FakeAccountRepository accounts;
  late ProviderContainer container;

  AccountActions actionsFor(
    List<Account> seed, {
    List<Transaction> transactions = const <Transaction>[],
  }) {
    accounts = _FakeAccountRepository(seed);
    container = ProviderContainer(
      overrides: [
        accountRepositoryProvider.overrideWithValue(accounts),
        transactionRepositoryProvider
            .overrideWithValue(_FakeTransactionRepository(transactions)),
      ],
    );
    addTearDown(container.dispose);
    return container.read(accountActionsProvider);
  }

  group('the opening figure stays out of the ordinary edit paths', () {
    // The invariant this whole design is arranged around. `copyWith` runs on
    // every rename, re-type and limit change; if it ever learns to take an
    // opening balance, that figure becomes movable *silently* and every
    // balance derived since moves with it. These two tests are what a
    // well-meant "just add the parameter" has to fail against.
    test('copyWith leaves the opening balance where it was', () {
      final card = _card(owingMinor: 2500000);

      final renamed = card.copyWith(name: 'CIB Platinum');

      expect(renamed.openingBalance, Money.egp(-2500000));
      expect(renamed.openingBalanceDate, isNull);
    });

    test('an ordinary update writes the opening figure back unchanged',
        () async {
      final actions = actionsFor([_card(owingMinor: 2500000)]);

      await actions.update(_card(owingMinor: 2500000), name: 'CIB Platinum');

      final written = accounts.updated.single;
      expect(written.name, 'CIB Platinum');
      expect(written.openingBalance, Money.egp(-2500000));
      expect(written.openingBalanceDate, isNull);
    });
  });

  group('restating what a card started owing', () {
    test('writes the amount and the date together', () async {
      // Both columns, or neither. A restated amount left on the old date is
      // the double-count `deriveAccountBalance`'s date guard exists to kill:
      // a null date means "beginning of time", so every imported row from
      // before the corrected figure is applied on top of a figure that
      // already contains it.
      final card = _card(owingMinor: 2500000);
      final actions = actionsFor([card]);
      final asOf = DateTime(2026, 8, 24, 14, 30, 5);

      await actions.restateOpeningBalance(
        card,
        openingBalance: Money.egp(-1800000),
        asOf: asOf,
      );

      final written = accounts.updated.single;
      expect(written.openingBalance, Money.egp(-1800000));
      expect(written.openingBalanceDate, asOf);
    });

    test('goes through update, which writes the whole row', () async {
      // Not `updateBalance`, which writes `current_balance_minor` alone. The
      // restatement would return successfully, invalidate every provider, and
      // change nothing on disk.
      final card = _card(owingMinor: 2500000);
      final actions = actionsFor([card]);

      await actions.restateOpeningBalance(
        card,
        openingBalance: Money.egp(-1800000),
        asOf: DateTime(2026, 8, 24, 14, 30),
      );

      expect(accounts.updated, hasLength(1));
      expect(accounts.accounts.single.openingBalance, Money.egp(-1800000));
    });

    test('a debt stated positive is not what gets stored', () async {
      // The sign convention, pinned at the layer that stores it. A card owing
      // E£18,000 holds −1,800,000; stored +1,800,000 it reads as a pool of
      // money, `outstandingBalance` clamps the debt to zero, and the whole
      // limit reports as available.
      final card = _card(owingMinor: 2500000, limitMinor: 5000000);
      final actions = actionsFor([card]);

      await actions.restateOpeningBalance(
        card,
        openingBalance: Money.egp(-1800000),
        asOf: DateTime(2026, 8, 24, 14, 30),
      );

      final stored = accounts.accounts.single;
      expect(stored.openingBalance.isNegative, isTrue);
      expect(stored.outstandingBalance, Money.egp(1800000));
      expect(stored.availableCredit, Money.egp(3200000));
    });

    test('re-derives the balance so the corrected figure is on screen',
        () async {
      // Without the sync the database holds the corrected opening balance
      // while `current_balance_minor` still holds the one derived from the
      // old figure. The user corrects the debt, watches nothing move, and has
      // no way to tell whether it worked.
      final card = _card(owingMinor: 2500000);
      final actions = actionsFor(
        [card],
        transactions: [
          _tx(amountMinor: 40000, date: DateTime(2026, 8, 25)),
        ],
      );

      await actions.restateOpeningBalance(
        card,
        openingBalance: Money.egp(-1800000),
        asOf: DateTime(2026, 8, 24, 14, 30),
      );

      // −1,800,000 restated, less the E£400 purchase dated after it.
      expect(accounts.balanceWrites, [(_cardId.value, -1840000)]);
      expect(accounts.accounts.single.currentBalance, Money.egp(-1840000));
    });

    test('rows from before the restated date are not counted again', () async {
      // The reason the date has to move with the amount. The user is stating
      // what the card owed on the 24th, so the June purchase is already inside
      // that figure — applying it again would overstate the debt by E£400.
      final card = _card(owingMinor: 2500000);
      final actions = actionsFor(
        [card],
        transactions: [
          _tx(amountMinor: 40000, date: DateTime(2026, 6, 1)),
        ],
      );

      await actions.restateOpeningBalance(
        card,
        openingBalance: Money.egp(-1800000),
        asOf: DateTime(2026, 8, 24, 14, 30),
      );

      expect(accounts.accounts.single.currentBalance, Money.egp(-1800000));
    });

    test('a figure in another currency is refused rather than stored',
        () async {
      // `_requireCurrency` is the release-mode guard behind `Account`'s
      // debug-only assert. The columns are currency-less integers, so a USD
      // figure written onto an EGP account comes back as that many pounds.
      final card = _card(owingMinor: 2500000);
      final actions = actionsFor([card]);

      expect(
        () => actions.restateOpeningBalance(
          card,
          openingBalance: Money.fromMinor(-1800000, Currency.usd),
          asOf: DateTime(2026, 8, 24, 14, 30),
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect(accounts.updated, isEmpty);
    });
  });

  group('restating what a bank account started with', () {
    test('is the same operation, differing only in sign', () async {
      // Scoped to every account and not only to cards: a migrated bank account
      // inherited the same unstated figure and the same null date.
      final bank = _bank(holdingMinor: 5600000);
      final actions = actionsFor([bank]);
      final asOf = DateTime(2026, 8, 24, 14, 30, 5);

      await actions.restateOpeningBalance(
        bank,
        openingBalance: Money.egp(7200000),
        asOf: asOf,
      );

      final written = accounts.updated.single;
      expect(written.openingBalance, Money.egp(7200000));
      expect(written.openingBalanceDate, asOf);
      expect(written.outstandingBalance, isNull);
    });
  });

  group('previewing the restatement before it is committed', () {
    test('reports the balance the account will end up showing', () async {
      final card = _card(owingMinor: 2500000);
      final actions = actionsFor(
        [card],
        transactions: [
          _tx(amountMinor: 40000, date: DateTime(2026, 8, 25)),
        ],
      );

      final preview = await actions.previewOpeningRestatement(
        card,
        openingBalance: Money.egp(-1800000),
        asOf: DateTime(2026, 8, 24, 14, 30),
      );

      expect(preview.balance, Money.egp(-1840000));
      expect(preview.supersededByBank, isFalse);
    });

    test('writes nothing', () async {
      final card = _card(owingMinor: 2500000);
      final actions = actionsFor([card]);

      await actions.previewOpeningRestatement(
        card,
        openingBalance: Money.egp(-1800000),
        asOf: DateTime(2026, 8, 24, 14, 30),
      );

      expect(accounts.updated, isEmpty);
      expect(accounts.balanceWrites, isEmpty);
      expect(accounts.accounts.single.openingBalance, Money.egp(-2500000));
    });

    test('says when a quoted bank balance will supersede the correction',
        () async {
      // The case that would otherwise be baffling. On an asset account
      // `deriveAccountBalance` starts from the newest quoted balance and the
      // opening figure never enters the sum, so restating it correctly moves
      // nothing at all. A user told only the unchanged figure reads that as a
      // failed save and tries again with a larger number.
      final bank = _bank(holdingMinor: 5600000);
      final actions = actionsFor(
        [bank],
        transactions: [
          _tx(
            accountId: _bankId,
            amountMinor: 40000,
            date: DateTime(2026, 8, 25),
            reportedBalanceMinor: 3300000,
          ),
        ],
      );

      final preview = await actions.previewOpeningRestatement(
        bank,
        openingBalance: Money.egp(9900000),
        asOf: DateTime(2026, 8, 24, 14, 30),
      );

      expect(preview.supersededByBank, isTrue);
      expect(preview.balance, Money.egp(3300000));
    });

    test('a card is never superseded, so its correction always bites',
        () async {
      // `_newestReportedBalance` refuses to anchor a liability at all — a
      // quoted figure on a card does not say which of its several "balances"
      // it names. That refusal is exactly why the opening figure is the whole
      // basis of a card's debt, and why this operation had to be built.
      final card = _card(owingMinor: 2500000);
      final actions = actionsFor(
        [card],
        transactions: [
          _tx(
            amountMinor: 40000,
            date: DateTime(2026, 8, 25),
            reportedBalanceMinor: 450000,
          ),
        ],
      );

      final preview = await actions.previewOpeningRestatement(
        card,
        openingBalance: Money.egp(-1800000),
        asOf: DateTime(2026, 8, 24, 14, 30),
      );

      expect(preview.supersededByBank, isFalse);
      expect(preview.balance, Money.egp(-1840000));
    });
  });

  group('Account.withRestatedOpeningBalance', () {
    test('carries the derived balance over rather than guessing at it', () {
      // `currentBalance` is derived, not stated. `AccountBalanceSync` rewrites
      // it a moment later from the rows; setting it to the stated figure here
      // would be wrong for any account with movements since, and visible for
      // exactly as long as it took to be overwritten.
      final card = _card(owingMinor: 2500000, currentMinor: -2540000);

      final restated = card.withRestatedOpeningBalance(
        openingBalance: Money.egp(-1800000),
        asOf: DateTime(2026, 8, 24, 14, 30),
      );

      expect(restated.currentBalance, Money.egp(-2540000));
      expect(restated.openingBalance, Money.egp(-1800000));
    });

    test('leaves everything else alone', () {
      final card = _card(owingMinor: 2500000, limitMinor: 5000000);

      final restated = card.withRestatedOpeningBalance(
        openingBalance: Money.egp(-1800000),
        asOf: DateTime(2026, 8, 24, 14, 30),
        updatedAt: _createdAt,
      );

      expect(restated.id, card.id);
      expect(restated.name, card.name);
      expect(restated.accountClass, card.accountClass);
      expect(restated.creditLimit, card.creditLimit);
      expect(restated.createdAt, card.createdAt);
    });
  });
}
