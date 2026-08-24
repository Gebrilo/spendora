import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/providers/budget_providers.dart';
import 'package:spendora/application/providers/repository_providers.dart';
import 'package:spendora/application/services/budget/envelope_spend_sync.dart';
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
import 'package:spendora/presentation/screens/transactions/review_inbox_screen.dart';
import '../../../test_utils/fake_budget_periods.dart';

/// The tests below drive the real [TransactionActions], so the row the screen
/// writes is the row this repository ends up holding. That is deliberate: the
/// central claim - a transfer is *one* row, not a second one alongside the
/// original - is only observable if nothing between the tap and the table is
/// stubbed out.
class _FakeTransactionRepository implements TransactionRepository {
  _FakeTransactionRepository(this.rows);

  List<Transaction> rows;

  /// Every row the destination account would have to look at to know its
  /// balance. Faithful to the real query because the whole transfer model
  /// rests on it: a transfer names its destination only in
  /// `transfer_to_account_id`, and a fake that answered `getByAccount` here
  /// would report a card payment as having reached nowhere.
  @override
  Future<List<Transaction>> getAffectingAccount(AccountId accountId) async {
    return rows
        .where((row) =>
            row.accountId == accountId || row.transferToAccountId == accountId)
        .toList();
  }

  @override
  Future<List<Transaction>> getNeedsReview() async =>
      rows.where((row) => row.needsReview).toList();

  @override
  Future<int> getNeedsReviewCount() async => (await getNeedsReview()).length;

  @override
  Future<Transaction> update(Transaction transaction) async {
    rows = [
      for (final row in rows)
        if (row.id == transaction.id) transaction else row,
    ];
    return transaction;
  }

  @override
  Future<Transaction> create(Transaction transaction) async {
    rows = [...rows, transaction];
    return transaction;
  }

  @override
  Future<Transaction?> getById(TransactionId id) async {
    for (final row in rows) {
      if (row.id == id) return row;
    }
    return null;
  }

  @override
  Future<List<Transaction>> getFiltered(TransactionFilter filter) async => rows;

  @override
  Future<List<Transaction>> getByAccount(AccountId accountId) async =>
      rows.where((row) => row.accountId == accountId).toList();

  @override
  Future<int> countByAccount(AccountId accountId) async =>
      (await getByAccount(accountId)).length;

  @override
  Future<List<Transaction>> getByEnvelope(EnvelopeId envelopeId) async =>
      rows.where((row) => row.envelopeId == envelopeId).toList();

  @override
  Future<bool> existsByHash(String sourceReferenceHash) async =>
      rows.any((row) => row.sourceReferenceHash == sourceReferenceHash);

  @override
  Future<Transaction?> findByHash(String sourceReferenceHash) async {
    for (final row in rows) {
      if (row.sourceReferenceHash == sourceReferenceHash) return row;
    }
    return null;
  }

  @override
  Future<List<Transaction>> getByDateRange(DateTime start, DateTime end) async =>
      rows;

  @override
  Future<Transaction?> latestWithReportedBalance(AccountId accountId) async =>
      null;

  @override
  Future<Transaction> confirm(TransactionId id) async => throw UnimplementedError();

  @override
  Future<Transaction> ignore(TransactionId id) async => throw UnimplementedError();

  @override
  Future<void> delete(TransactionId id) async {
    rows = rows.where((row) => row.id != id).toList();
  }

  @override
  Stream<List<Transaction>> watchFiltered(TransactionFilter filter) =>
      Stream.value(rows);

  @override
  Stream<List<Transaction>> watchNeedsReview() =>
      Stream.fromFuture(getNeedsReview());

  @override
  Stream<int> watchNeedsReviewCount() => Stream.fromFuture(getNeedsReviewCount());
}

/// Serves a fixed list, already in display order, and records balance writes so
/// a test can read what the transfer did to each end of it.
class _FakeAccountRepository implements AccountRepository {
  _FakeAccountRepository(this.accounts);

  List<Account> accounts;

  Account byId(AccountId id) => accounts.firstWhere((a) => a.id == id);

  @override
  Future<List<Account>> getAll() async => accounts;

  @override
  Future<List<Account>> getActive() async =>
      accounts.where((a) => a.isActive).toList();

  @override
  Future<Account?> getById(AccountId id) async {
    for (final account in accounts) {
      if (account.id == id) return account;
    }
    return null;
  }

  @override
  Future<Account> getCashAccount() async => throw UnimplementedError();

  @override
  Future<Account> create(Account account) async => account;

  @override
  Future<Account> update(Account account) async => account;

  @override
  Future<void> delete(AccountId id) async {}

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
  Future<void> reorder(List<AccountId> orderedIds) async {}

  @override
  Stream<List<Account>> watchAll() => Stream.value(accounts);

  @override
  Stream<List<Account>> watchActive() => Stream.value(accounts);
}

/// Enough of the envelope table for `EnvelopeSpendSync` to run against, so the
/// spent total a reclassified row leaves behind is recomputed for real rather
/// than taken on trust.
class _FakeEnvelopeRepository implements EnvelopeRepository {
  _FakeEnvelopeRepository(this.envelopes);

  List<Envelope> envelopes;
  final Map<String, int> alertLevels = {};

  Envelope byId(EnvelopeId id) => envelopes.firstWhere((e) => e.id == id);

  @override
  Future<Envelope?> getById(EnvelopeId id) async {
    for (final envelope in envelopes) {
      if (envelope.id == id) return envelope;
    }
    return null;
  }

  @override
  Future<void> updateSpentAmount(EnvelopeId id, Money amount) async {
    envelopes = [
      for (final envelope in envelopes)
        if (envelope.id == id) envelope.copyWith(spentAmount: amount) else envelope,
    ];
  }

  @override
  Future<int> getAlertLevel(EnvelopeId id) async => alertLevels[id.value] ?? 0;

  @override
  Future<void> setAlertLevel(EnvelopeId id, int level) async {
    alertLevels[id.value] = level;
  }

  @override
  Future<List<Envelope>> getByBudgetPeriod(BudgetPeriodId periodId) async =>
      envelopes;

  @override
  Future<List<Envelope>> getActiveByBudgetPeriod(BudgetPeriodId periodId) async =>
      envelopes.where((e) => !e.isArchived).toList();

  @override
  Future<Envelope> create(Envelope envelope) async => envelope;

  @override
  Future<Envelope> update(Envelope envelope) async => envelope;

  @override
  Future<void> archive(EnvelopeId id) async {}

  @override
  Future<void> unarchive(EnvelopeId id) async {}

  @override
  Future<void> delete(EnvelopeId id) async {}

  @override
  Future<void> reorder(List<EnvelopeId> orderedIds) async {}

  @override
  Future<void> transferMoney({
    required EnvelopeId fromId,
    required EnvelopeId toId,
    required Money amount,
  }) async {}

  @override
  Stream<List<Envelope>> watchByBudgetPeriod(BudgetPeriodId periodId) =>
      Stream.value(envelopes);

  @override
  Stream<List<Envelope>> watchActiveByBudgetPeriod(BudgetPeriodId periodId) =>
      Stream.value(envelopes);
}

final _cibCurrentId = AccountId('cib-current');
final _cibSavingsId = AccountId('cib-savings');
final _qnbCardId = AccountId('qnb-card');
final _pendingId = TransactionId('pending-1');
final _groceriesId = EnvelopeId('groceries');

/// Already carrying the E£1,000 the pending row put on it, so a reclassification
/// that leaves the envelope alone shows up as a total that never came down.
Envelope _groceries() {
  final now = DateTime(2026, 8, 1);
  return Envelope(
    id: _groceriesId,
    name: 'Groceries',
    icon: 'shopping_cart',
    budgetPeriodId: BudgetPeriodId('period-1'),
    allocatedAmount: Money.egpMajor(5000),
    spentAmount: Money.egpMajor(1000),
    rolloverMode: RolloverMode.positiveOnly,
    rolloverAmount: Money.egpMajor(0),
    createdAt: now,
    updatedAt: now,
  );
}

Account _account({
  required AccountId id,
  required String name,
  required AccountType type,
  required AccountClass accountClass,
  required String institution,
  required double balance,
}) {
  final now = DateTime(2026, 8, 1);
  return Account(
    id: id,
    name: name,
    type: type,
    accountClass: accountClass,
    institution: institution,
    currentBalance: Money.egpMajor(balance),
    openingBalance: Money.egpMajor(balance),
    currency: Currency.egp,
    createdAt: now,
    updatedAt: now,
  );
}

List<Account> _accounts() => [
      _account(
        id: _cibCurrentId,
        name: 'Current',
        type: AccountType.bank,
        accountClass: AccountClass.asset,
        institution: 'CIB',
        balance: 20000,
      ),
      _account(
        id: _cibSavingsId,
        name: 'Savings',
        type: AccountType.bank,
        accountClass: AccountClass.asset,
        institution: 'CIB',
        balance: 5000,
      ),
      // A different bank from the source, and a liability. Paying this card
      // from the CIB account is the case the whole feature exists for.
      _account(
        id: _qnbCardId,
        name: 'Credit Card',
        type: AccountType.creditCard,
        accountClass: AccountClass.liability,
        institution: 'QNB',
        balance: -8000,
      ),
    ];

/// An imported debit sitting in the inbox: real money that left CIB, which the
/// parser could not place. It is a card payment, so calling it spending would
/// count the same money twice.
Transaction _pending() {
  final now = DateTime(2026, 8, 20);
  return Transaction(
    id: _pendingId,
    accountId: _cibCurrentId,
    transactionType: TransactionType.purchase,
    amount: Money.egpMajor(1000),
    merchantRaw: 'QNB CARD PAYMENT',
    merchantNormalized: 'QNB Card Payment',
    transactionDate: now,
    source: TransactionSource.androidSms,
    sourceReferenceHash: 'hash-of-the-sms',
    status: TransactionStatus.needsReview,
    createdAt: now,
    updatedAt: now,
  );
}

void main() {
  late _FakeTransactionRepository transactions;
  late _FakeAccountRepository accounts;

  setUp(() {
    transactions = _FakeTransactionRepository([_pending()]);
    accounts = _FakeAccountRepository(_accounts());
  });

  Widget subject() {
    return ProviderScope(
      overrides: [
        transactionRepositoryProvider.overrideWithValue(transactions),
        accountRepositoryProvider.overrideWithValue(accounts),
        // Envelopes are pinned rather than read through a budget period, so
        // nothing in these tests reaches SQLite for the expense tab. The sheet
        // asks for the envelopes of the *reviewed row's* date now, so the
        // override moved with it.
        envelopesForDateProvider
            .overrideWith((ref, date) async => <Envelope>[]),
      ],
      child: const MaterialApp(home: ReviewInboxScreen()),
    );
  }

  /// Opens the review sheet on the single pending card and selects [kind].
  Future<void> openSheet(WidgetTester tester, String kind) async {
    await tester.pumpWidget(subject());
    await tester.pumpAndSettle();

    await tester.tap(find.text('Categorize'));
    await tester.pumpAndSettle();

    await tester.tap(
      find.descendant(
        of: find.byKey(reviewKindSelectorKey),
        matching: find.text(kind),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('review inbox transfer', () {
    testWidgets('the sheet offers expense, income and transfer',
        (tester) async {
      await tester.pumpWidget(subject());
      await tester.pumpAndSettle();

      await tester.tap(find.text('Categorize'));
      await tester.pumpAndSettle();

      final selector = find.byKey(reviewKindSelectorKey);
      expect(selector, findsOneWidget);
      for (final kind in ['Expense', 'Income', 'Transfer']) {
        expect(
          find.descendant(of: selector, matching: find.text(kind)),
          findsOneWidget,
          reason: '$kind must be one of the three ways to record a row',
        );
      }
    });

    testWidgets('a credit card is offered as a destination', (tester) async {
      await openSheet(tester, 'Transfer');

      // Paying a card is the central case, and a card is a liability account.
      // A destination list filtered to assets would leave the user no way to
      // record it, and they would fall back to calling it spending - the
      // double count this feature exists to prevent.
      expect(find.byKey(reviewTransferToOptionKey(_qnbCardId)), findsOneWidget);
    });

    testWidgets('the source account is not offered as a destination',
        (tester) async {
      await openSheet(tester, 'Transfer');

      // The source starts on the account the money actually left.
      expect(find.byKey(reviewTransferToOptionKey(_cibCurrentId)), findsNothing);
      expect(find.byKey(reviewTransferToOptionKey(_cibSavingsId)), findsOneWidget);
      expect(find.byKey(reviewTransferToOptionKey(_qnbCardId)), findsOneWidget);

      // Moving the source moves the hole in the destination list with it, so
      // the two can never name the same account. Enforced by what is offered,
      // not by a complaint after the fact.
      await tester.tap(find.byKey(reviewTransferFromOptionKey(_cibSavingsId)));
      await tester.pumpAndSettle();

      expect(find.byKey(reviewTransferToOptionKey(_cibSavingsId)), findsNothing);
      expect(find.byKey(reviewTransferToOptionKey(_cibCurrentId)), findsOneWidget);
    });

    testWidgets('choosing the destination already held clears it',
        (tester) async {
      await openSheet(tester, 'Transfer');

      await tester.tap(find.byKey(reviewTransferToOptionKey(_qnbCardId)));
      await tester.pumpAndSettle();

      // Now make the destination the source. The destination cannot survive
      // that, and the save must not be offered as though it could.
      await tester.tap(find.byKey(reviewTransferFromOptionKey(_qnbCardId)));
      await tester.pumpAndSettle();

      final save = tester.widget<FilledButton>(
        find.byKey(reviewTransferSaveKey),
      );
      expect(save.onPressed, isNull);
    });

    testWidgets('recording a transfer rewrites the one row', (tester) async {
      await openSheet(tester, 'Transfer');

      await tester.tap(find.byKey(reviewTransferToOptionKey(_qnbCardId)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(reviewTransferSaveKey));
      await tester.pumpAndSettle();

      // One row, from the sending account's point of view, naming its
      // destination. A second row would credit the card twice.
      expect(transactions.rows, hasLength(1));

      final row = transactions.rows.single;
      expect(row.id, _pendingId, reason: 'the imported row itself is rewritten');
      expect(row.accountId, _cibCurrentId);
      expect(row.transferToAccountId, _qnbCardId);
      expect(row.transactionType, TransactionType.transfer);
      expect(row.status, TransactionStatus.confirmed);
      expect(row.needsReview, isFalse);
      // The SMS this came from must stay deduplicated. Deleting the row and
      // adding a fresh transfer would drop this hash, and the next scan would
      // import the payment again as an expense.
      expect(row.sourceReferenceHash, 'hash-of-the-sms');
      expect(row.amount, Money.egpMajor(1000));
    });

    testWidgets('a transfer is neither spending nor income', (tester) async {
      await openSheet(tester, 'Transfer');

      await tester.tap(find.byKey(reviewTransferToOptionKey(_qnbCardId)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(reviewTransferSaveKey));
      await tester.pumpAndSettle();

      final row = transactions.rows.single;
      expect(row.isExpense, isFalse);
      expect(row.isIncome, isFalse);
      expect(row.isTransfer, isTrue);
      // No envelope, so nothing counts it as spent. A transfer left budgeted
      // against an envelope is the double count wearing a different hat.
      expect(row.envelopeId, isNull);
      expect(row.affectsEnvelope, isFalse);
    });

    testWidgets('paying the card moves both ends of the one row',
        (tester) async {
      await openSheet(tester, 'Transfer');

      await tester.tap(find.byKey(reviewTransferToOptionKey(_qnbCardId)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(reviewTransferSaveKey));
      await tester.pumpAndSettle();

      // E£1,000 left CIB and landed on the QNB card, reducing the debt. The
      // destination is reached only through `transfer_to_account_id`; if that
      // is not written, the card is untouched and the money has vanished.
      expect(
        accounts.byId(_cibCurrentId).currentBalance,
        Money.egpMajor(19000),
      );
      expect(
        accounts.byId(_qnbCardId).currentBalance,
        Money.egpMajor(-7000),
      );
    });

    testWidgets('the reviewed row leaves the inbox', (tester) async {
      await openSheet(tester, 'Transfer');

      await tester.tap(find.byKey(reviewTransferToOptionKey(_qnbCardId)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(reviewTransferSaveKey));
      await tester.pumpAndSettle();

      expect(find.text('Nothing to review'), findsOneWidget);
    });
  });

  // A row can reach the inbox with an envelope already on it: ingestion stores
  // the categorizer's guess and *still* asks for review when its confidence is
  // middling. Without that starting state, "a transfer carries no envelope" is
  // a claim about a row that never had one - true of any implementation, and
  // therefore evidence about none.
  group('a transfer that arrived already budgeted', () {
    late _FakeEnvelopeRepository envelopes;

    setUp(() {
      envelopes = _FakeEnvelopeRepository([_groceries()]);
      transactions = _FakeTransactionRepository([
        _pending().copyWith(envelopeId: _groceriesId),
      ]);
    });

    Widget budgetedSubject() {
      return ProviderScope(
        overrides: [
          transactionRepositoryProvider.overrideWithValue(transactions),
          accountRepositoryProvider.overrideWithValue(accounts),
          envelopeRepositoryProvider.overrideWithValue(envelopes),
          envelopesForDateProvider
              .overrideWith((ref, date) async => envelopes.envelopes),
          // Built over the fakes so the spend recomputation actually runs; the
          // real provider would reach the notification stack for its callbacks.
          envelopeSpendSyncProvider.overrideWithValue(
            EnvelopeSpendSync(
              periodRepository: FakeBudgetPeriods.openEnded(),
              envelopeRepository: envelopes,
              transactionRepository: transactions,
              accountRepository: accounts,
            ),
          ),
        ],
        child: const MaterialApp(home: ReviewInboxScreen()),
      );
    }

    testWidgets('recording it as a transfer takes it out of the envelope',
        (tester) async {
      await tester.pumpWidget(budgetedSubject());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Categorize'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byKey(reviewKindSelectorKey),
          matching: find.text('Transfer'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(reviewTransferToOptionKey(_qnbCardId)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(reviewTransferSaveKey));
      await tester.pumpAndSettle();

      // The envelope is dropped, not merely made irrelevant. A card payment
      // left sitting in Groceries is the double count wearing a category.
      expect(transactions.rows.single.envelopeId, isNull);
      // And the envelope it left is re-derived, so the E£1,000 it was
      // inflating the total by comes straight back off.
      expect(envelopes.byId(_groceriesId).spentAmount, Money.egpMajor(0));
    });
  });
}
