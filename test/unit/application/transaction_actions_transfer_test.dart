import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/providers/repository_providers.dart';
import 'package:spendora/application/providers/transaction_actions.dart';
import 'package:spendora/application/services/budget/envelope_spend_sync.dart';
import 'package:spendora/domain/entities/account.dart';
import 'package:spendora/domain/entities/envelope.dart';
import 'package:spendora/domain/entities/transaction.dart';
import 'package:spendora/domain/enums/account_class.dart';
import 'package:spendora/domain/enums/account_type.dart';
import 'package:spendora/domain/enums/currency.dart';
import 'package:spendora/domain/enums/transaction_source.dart';
import 'package:spendora/domain/enums/transaction_status.dart';
import 'package:spendora/domain/enums/transaction_type.dart';
import 'package:spendora/domain/repositories/account_repository.dart';
import 'package:spendora/domain/repositories/envelope_repository.dart';
import 'package:spendora/domain/repositories/transaction_repository.dart';
import 'package:spendora/domain/value_objects/entity_id.dart';
import 'package:spendora/domain/value_objects/money.dart';
import '../../test_utils/fake_budget_periods.dart';

/// What `TransactionActions.markAsTransfer` may carry when it moves a row to
/// another account, and what it must not.
///
/// **The defect (C2).** The method rewrote the row with
/// `transaction.clearEnvelope().copyWith(accountId: fromAccountId, ...)`.
/// `copyWith` carries every field it is not handed - and cannot null one even
/// if asked, because a null argument means "leave it" - so `reportedBalance`
/// went along for the ride. The review inbox's transfer sheet initialises
/// *From* to the row's current account but lets the user pick **any** account,
/// so the repair flow that exists precisely *because* resolution guessed wrong
/// took bank A's quoted balance and made it the authoritative anchor for
/// account B in `deriveAccountBalance` - which overrides every movement before
/// it, so nothing later recovers.
///
/// **Composed with C1** it is a two-tap path to the worst outcome: review a
/// purchase whose message quoted a balance, choose Transfer, set *From* to the
/// credit card. The card's debt clamps to zero and its whole limit reads as
/// available. Both halves are fixed and either alone stops that path; the
/// end-to-end test below asserts the outcome rather than which guard produced
/// it, so it stands whichever one a future change reaches for first.
///
/// **What these tests run:** the real `TransactionActions`, the real
/// `AccountBalanceSync` behind `accountBalanceSyncProvider`, and the real
/// derivation. Only the three repositories are stood in for. So the balance
/// asserted is the figure that would be written to
/// `accounts.current_balance_minor` and read off Home.
const _bankId = AccountId('acc-bank');
const _otherId = AccountId('acc-other');
const _cardId = AccountId('acc-card');

final _createdAt = DateTime(2026, 8, 1);

Account _asset(AccountId id, {required int openingMinor}) => Account(
      id: id,
      name: id.value,
      type: AccountType.bank,
      accountClass: AccountClass.asset,
      currentBalance: Money.egp(openingMinor),
      openingBalance: Money.egp(openingMinor),
      currency: Currency.egp,
      createdAt: _createdAt,
      updatedAt: _createdAt,
    );

/// A credit card owing [owingMinor], which a liability stores negated.
Account _card(AccountId id, {required int owingMinor, required int limitMinor})
    => Account(
      id: id,
      name: id.value,
      type: AccountType.creditCard,
      accountClass: AccountClass.liability,
      currentBalance: Money.egp(-owingMinor),
      openingBalance: Money.egp(-owingMinor),
      creditLimit: Money.egp(limitMinor),
      currency: Currency.egp,
      createdAt: _createdAt,
      updatedAt: _createdAt,
    );

/// An imported purchase whose message quoted the account's balance.
///
/// This is the row the review inbox offers "Transfer" on: an SMS the parser
/// read as a charge, carrying the figure the bank stated alongside it.
Transaction _importedPurchase({
  AccountId accountId = _bankId,
  int amountMinor = 10000,
  int? reportedBalanceMinor = 450000,
}) {
  final when = DateTime(2026, 8, 19, 12);
  return Transaction(
    id: const TransactionId('tx-1'),
    accountId: accountId,
    envelopeId: const EnvelopeId('env-groceries'),
    transactionType: TransactionType.purchase,
    amount: Money.egp(amountMinor),
    merchantRaw: 'CARREFOUR MAADI',
    merchantNormalized: 'Carrefour',
    transactionDate: when,
    source: TransactionSource.androidSms,
    sourceReferenceHash: 'hash-of-the-sms',
    confidenceScore: 0.75,
    status: TransactionStatus.needsReview,
    notes: 'from the inbox',
    transferGroupId: 'group-7',
    reportedBalance: reportedBalanceMinor == null
        ? null
        : Money.egp(reportedBalanceMinor),
    createdAt: when,
    updatedAt: when,
  );
}

class _FakeAccounts implements AccountRepository {
  _FakeAccounts(this.accounts);

  List<Account> accounts;

  Account of(AccountId id) =>
      accounts.firstWhere((account) => account.id == id);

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
    accounts = [
      for (final account in accounts)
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

/// Stand-in for the transactions table. `update` replaces the stored row, so a
/// test reads back what was actually persisted rather than what the method
/// happened to return.
class _FakeTransactions implements TransactionRepository {
  _FakeTransactions(this.rows);

  List<Transaction> rows;

  Transaction get single => rows.single;

  @override
  Future<Transaction> update(Transaction transaction) async {
    rows = [
      for (final row in rows)
        if (row.id == transaction.id) transaction else row,
    ];
    return transaction;
  }

  @override
  Future<List<Transaction>> getAffectingAccount(AccountId accountId) async {
    // The same filter the real SQL applies.
    return rows
        .where((tx) =>
            tx.accountId == accountId || tx.transferToAccountId == accountId)
        .toList();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}

/// An envelopes table with nothing in it.
///
/// `getById` answers null rather than throwing, which is the state
/// `EnvelopeSpendSync.sync` treats as a no-op. The row under test carries an
/// envelope, so the sync is genuinely reached; what it would do to that
/// envelope's spent total is `envelope_spend_sync`'s subject, not this file's.
class _NoEnvelopes implements EnvelopeRepository {
  @override
  Future<Envelope?> getById(EnvelopeId id) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} not used by this test');
}

void main() {
  late _FakeAccounts accounts;
  late _FakeTransactions transactions;
  late ProviderContainer container;

  void build({
    required List<Account> withAccounts,
    required List<Transaction> withRows,
  }) {
    accounts = _FakeAccounts(withAccounts);
    transactions = _FakeTransactions(withRows);
    container = ProviderContainer(overrides: [
      accountRepositoryProvider.overrideWithValue(accounts),
      transactionRepositoryProvider.overrideWithValue(transactions),
      // Overridden rather than left real only because the real one pulls in
      // the notification dispatcher. The envelope sync itself is genuine, and
      // it does nothing here: the row's envelope is cleared and the set handed
      // to `syncAll` is empty.
      envelopeSpendSyncProvider.overrideWithValue(
        EnvelopeSpendSync(
          periodRepository: FakeBudgetPeriods.openEnded(),
          envelopeRepository: _NoEnvelopes(),
          transactionRepository: transactions,
          accountRepository: accounts,
        ),
      ),
    ]);
    addTearDown(container.dispose);
  }

  TransactionActions actions() => container.read(transactionActionsProvider);

  group('markAsTransfer does not carry a quoted balance to another account',
      () {
    test('the stored row keeps no reported balance', () async {
      build(
        withAccounts: [
          _asset(_bankId, openingMinor: 500000),
          _asset(_otherId, openingMinor: 20000),
        ],
        withRows: [_importedPurchase()],
      );

      await actions().markAsTransfer(
        _importedPurchase(),
        fromAccountId: _otherId,
        toAccountId: _bankId,
      );

      expect(transactions.single.reportedBalance, isNull,
          reason: "bank A's statement of its own balance is not account B's");
    });

    test("the other account's balance is derived, not replaced by A's figure",
        () async {
      // The consequence, through the real derivation. `_otherId` opened at
      // 20,000 and this row now takes 100 out of it, so 19,900. Carrying the
      // reported balance across makes the row an anchor on `_otherId` and the
      // whole balance becomes 450,000 - the bank's figure for a different
      // account, stated with total confidence.
      build(
        withAccounts: [
          _asset(_bankId, openingMinor: 500000),
          _asset(_otherId, openingMinor: 20000),
        ],
        withRows: [_importedPurchase(amountMinor: 100)],
      );

      await actions().markAsTransfer(
        _importedPurchase(amountMinor: 100),
        fromAccountId: _otherId,
        toAccountId: _bankId,
      );

      expect(accounts.of(_otherId).currentBalance, Money.egp(19900));
      expect(accounts.of(_otherId).currentBalance, isNot(Money.egp(450000)));
    });

    test('and it is dropped even when the account does not change', () async {
      // The deliberate call: dropped always, not only on an account change.
      // A conditional would make the field's survival depend on two ids
      // happening to be equal - invisible at the call site, and the transfer
      // sheet's default of `transaction.accountId` makes "unchanged" look
      // decided when it is only pre-filled. Losing an anchor understates a
      // balance until the bank speaks again; transplanting one states the
      // wrong balance confidently.
      build(
        withAccounts: [
          _asset(_bankId, openingMinor: 500000),
          _asset(_otherId, openingMinor: 20000),
        ],
        withRows: [_importedPurchase()],
      );

      await actions().markAsTransfer(
        _importedPurchase(),
        fromAccountId: _bankId,
        toAccountId: _otherId,
      );

      expect(transactions.single.accountId, _bankId);
      expect(transactions.single.reportedBalance, isNull);
    });

    test('nothing else the rebuild had to restate is lost', () async {
      // The cost of rebuilding field by field instead of reaching for
      // `copyWith`: a field left out is silently dropped. `sourceReferenceHash`
      // is the one that matters most - it is all that stops the SMS being
      // imported again on the next scan, reinstating the double count the
      // reclassification removed.
      build(
        withAccounts: [
          _asset(_bankId, openingMinor: 500000),
          _asset(_otherId, openingMinor: 20000),
        ],
        withRows: [_importedPurchase()],
      );

      await actions().markAsTransfer(
        _importedPurchase(),
        fromAccountId: _otherId,
        toAccountId: _bankId,
      );

      final stored = transactions.single;
      expect(stored.id, const TransactionId('tx-1'));
      expect(stored.sourceReferenceHash, 'hash-of-the-sms');
      expect(stored.amount, Money.egp(10000));
      expect(stored.merchantRaw, 'CARREFOUR MAADI');
      expect(stored.merchantNormalized, 'Carrefour');
      expect(stored.transactionDate, DateTime(2026, 8, 19, 12));
      expect(stored.source, TransactionSource.androidSms);
      expect(stored.confidenceScore, 0.75);
      expect(stored.notes, 'from the inbox');
      expect(stored.transferGroupId, 'group-7');
      expect(stored.createdAt, DateTime(2026, 8, 19, 12));

      // And the four the reclassification is *for*.
      expect(stored.accountId, _otherId);
      expect(stored.transferToAccountId, _bankId);
      expect(stored.transactionType, TransactionType.transfer);
      expect(stored.status, TransactionStatus.confirmed);
      expect(stored.envelopeId, isNull);
    });

    test('markAsIncome still keeps the balance, because it moves no row',
        () async {
      // The sibling, pinned so the two stay deliberately different rather than
      // accidentally the same. `markAsIncome` takes no account and cannot move
      // the row off the account the quote describes, so the anchor is still
      // this account's and throwing it away would lose a figure for nothing.
      build(
        withAccounts: [_asset(_bankId, openingMinor: 500000)],
        withRows: [_importedPurchase()],
      );

      await actions().markAsIncome(_importedPurchase());

      expect(transactions.single.reportedBalance, Money.egp(450000));
      expect(transactions.single.accountId, _bankId);
    });
  });

  group('the two-tap path from the review inbox to a card with no debt', () {
    // C1 and C2 composed, walked exactly as a user would: an imported purchase
    // whose message quoted a balance, reviewed, chosen as "Transfer", with
    // *From* set to the credit card the sheet was happy to offer.
    //
    // Asserted as an outcome, not as a mechanism. Two independent guards now
    // stop it - `markAsTransfer` drops the balance before it is stored, and
    // `deriveAccountBalance` refuses to anchor a liability on an asset-signed
    // figure even if one arrives some other way - and this test holds whichever
    // of them a later change removes first.
    setUp(() {
      build(
        withAccounts: [
          _asset(_bankId, openingMinor: 500000),
          _card(_cardId, owingMinor: 2500000, limitMinor: 5000000),
        ],
        withRows: [_importedPurchase(amountMinor: 100)],
      );
    });

    Future<void> reviewAsTransferFromTheCard() => actions().markAsTransfer(
          _importedPurchase(amountMinor: 100),
          fromAccountId: _cardId,
          toAccountId: _bankId,
        );

    test('the card still owes what it owed, plus the 100 that moved', () async {
      await reviewAsTransferFromTheCard();

      final card = accounts.of(_cardId);
      expect(card.currentBalance, Money.egp(-2500100));
      expect(card.currentBalance, isNot(Money.egp(450000)),
          reason: "the bank's quoted figure was never this card's balance");
    });

    test('the debt is still reported and the limit is not handed back',
        () async {
      await reviewAsTransferFromTheCard();

      final card = accounts.of(_cardId);
      expect(card.outstandingBalance, Money.egp(2500100),
          reason: 'the defect clamped this to zero');
      expect(card.availableCredit, Money.egp(2499900),
          reason: 'the defect reported the whole 5,000,000 limit as available');
    });

    test('and the row on the card carries no anchor at all', () async {
      await reviewAsTransferFromTheCard();

      expect(transactions.single.accountId, _cardId);
      expect(transactions.single.reportedBalance, isNull);
    });
  });
}
