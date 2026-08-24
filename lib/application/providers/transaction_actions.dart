import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/entities/transaction.dart';
import '../../domain/enums/transaction_source.dart';
import '../../domain/enums/transaction_status.dart';
import '../../domain/enums/transaction_type.dart';
import '../../domain/value_objects/entity_id.dart';
import '../../domain/value_objects/money.dart';
import 'account_providers.dart';
import 'budget_providers.dart';
import 'insights_providers.dart';
import 'message_ingestion_providers.dart';
import 'repository_providers.dart';
import 'transaction_providers.dart';

/// Write operations on transactions.
///
/// Amounts are always stored as unsigned magnitudes; the transaction type
/// carries the direction and [Transaction.signedAmount] applies the sign.
///
/// Every mutation re-syncs the affected envelopes' spent totals *and* the
/// account balances, then refreshes the providers the screens read from.
///
/// The account half was missing entirely: money recorded as spent came off the
/// envelope and left the account balance where it was, so Home showed the same
/// figure however much was entered against it, and there was nothing to derive
/// "how much is not yet in an envelope" from.
class TransactionActions {
  final Ref _ref;

  TransactionActions(this._ref);

  /// Records money leaving an account, optionally against an envelope.
  ///
  /// Refuses an envelope whose period does not contain [date] - see
  /// [_requireEnvelopeInPeriod]. The form's picker already offers only the right
  /// period's envelopes; this is what makes the rule true of the action rather
  /// than of one screen.
  Future<Transaction> addExpense({
    required Money amount,
    required String merchant,
    required DateTime date,
    EnvelopeId? envelopeId,
    TransactionType type = TransactionType.purchase,
    String? notes,
  }) async {
    if (envelopeId != null) {
      await _requireEnvelopeInPeriod(envelopeId, date);
    }

    final accountId = await _defaultAccountId();
    final now = DateTime.now();

    final transaction = Transaction(
      id: TransactionId.generate(),
      accountId: accountId,
      envelopeId: envelopeId,
      transactionType: type,
      amount: _magnitude(amount),
      merchantRaw: merchant.trim(),
      merchantNormalized: merchant.trim(),
      transactionDate: date,
      source: TransactionSource.manual,
      status: envelopeId == null
          ? TransactionStatus.needsReview
          : TransactionStatus.confirmed,
      notes: notes,
      createdAt: now,
      updatedAt: now,
    );

    return _persist(transaction, touched: {envelopeId});
  }

  /// Records money arriving in an account.
  Future<Transaction> addIncome({
    required Money amount,
    required String description,
    required DateTime date,
    String? notes,
  }) async {
    final accountId = await _defaultAccountId();
    final now = DateTime.now();

    final transaction = Transaction(
      id: TransactionId.generate(),
      accountId: accountId,
      transactionType: TransactionType.income,
      amount: _magnitude(amount),
      merchantRaw: description.trim(),
      merchantNormalized: description.trim(),
      transactionDate: date,
      source: TransactionSource.manual,
      status: TransactionStatus.confirmed,
      notes: notes,
      createdAt: now,
      updatedAt: now,
    );

    return _persist(transaction, touched: const {});
  }

  /// Records a cash withdrawal from an account.
  Future<Transaction> addAtmWithdrawal({
    required Money amount,
    required DateTime date,
    String? notes,
  }) async {
    final accountRepository = _ref.read(accountRepositoryProvider);
    final from = await _defaultAccountId();
    final cash = await accountRepository.getCashAccount();

    final transaction = Transaction.atmWithdrawal(
      fromAccountId: from,
      toAccountId: cash.id,
      amount: _magnitude(amount),
      transactionDate: date,
      notes: notes,
    );

    return _persist(transaction, touched: const {});
  }

  /// Records a transfer between two accounts.
  Future<Transaction> addTransfer({
    required Money amount,
    required AccountId fromAccountId,
    required AccountId toAccountId,
    required DateTime date,
    String? notes,
  }) async {
    final transaction = Transaction.transfer(
      fromAccountId: fromAccountId,
      toAccountId: toAccountId,
      amount: _magnitude(amount),
      transactionDate: date,
      notes: notes,
    );

    return _persist(transaction, touched: const {});
  }

  /// Rewrites an already-recorded transaction as a transfer between two of the
  /// user's own accounts.
  ///
  /// Rewrites rather than replaces, and both halves of that matter.
  ///
  /// It stays *one* row because that is what a transfer is here: written from
  /// the sending account's point of view, naming its destination in
  /// [Transaction.transferToAccountId], with no counterpart row anywhere. See
  /// [Transaction.transfer]. Adding a second row through [addTransfer] would
  /// credit the destination twice.
  ///
  /// It stays the *same* row because of `sourceReferenceHash`. That hash is
  /// the only thing stopping the bank message this came from being imported
  /// again, so deleting the row and adding a fresh transfer would bring the
  /// payment back as an expense on the next scan - reinstating the very double
  /// count the reclassification was meant to remove.
  ///
  /// The envelope goes. Money moved between the user's own accounts is neither
  /// spending nor income, and a transfer still budgeted against an envelope
  /// would go on being counted as spent. The envelope it is leaving is re-synced
  /// so the total it was inflating comes back down.
  ///
  /// The bank's quoted balance goes too, and that is the field this method got
  /// wrong. It used to reach for `copyWith`, which carries every field it is
  /// not handed - including `reportedBalance`, which it could not have nulled
  /// even if it tried, because a null argument to `copyWith` means "leave it".
  /// [fromAccountId] is chosen by the user from a sheet listing *every*
  /// account, so this method routinely moves the row somewhere else, and the
  /// quoted balance went with it: bank A's statement of its own balance became
  /// the authoritative anchor for account B in `deriveAccountBalance`, which
  /// overrides every movement before it. On a credit card that is a two-tap
  /// path to a card reporting no debt and its whole limit available. This is
  /// the repair flow for a resolution that already guessed wrong, so the row
  /// arriving here is the one least entitled to carry an anchor onto a new
  /// account.
  ///
  /// Dropped **always**, not only when [fromAccountId] differs from the row's
  /// current account. A conditional would make the field's survival depend on
  /// two ids happening to be equal - a rule invisible at the call site, whose
  /// safe branch is the rarer one, and which the transfer sheet's default of
  /// `transaction.accountId` makes look decided when it is only pre-filled. The
  /// cost is bounded and self-healing: the account falls back to its opening
  /// balance plus every movement since, and the next balance-bearing message
  /// re-anchors it. Losing an anchor understates a balance until the bank
  /// speaks again; transplanting one states the wrong balance with confidence.
  ///
  /// Rebuilt field by field rather than through `copyWith`, which is the same
  /// arrangement [markAsIncome] uses and for the same stated reason: a
  /// reclassification must decide every field in one visible list, so a stale
  /// one cannot survive by being unmentioned. Note that the two siblings decide
  /// `reportedBalance` differently and are consistent anyway - [markAsIncome]
  /// takes no account and so cannot move the row off the account the balance
  /// describes; this one takes the account as an argument and can.
  Future<Transaction> markAsTransfer(
    Transaction transaction, {
    required AccountId fromAccountId,
    required AccountId toAccountId,
  }) async {
    // The pickers exclude the source from the destinations, so reaching here is
    // a caller that built the pair some other way. Refusing beats storing a row
    // that claims money moved from an account to itself.
    if (fromAccountId == toAccountId) {
      throw ArgumentError.value(
        toAccountId.value,
        'toAccountId',
        'A transfer moves money between two different accounts',
      );
    }

    final previousEnvelope = transaction.envelopeId;
    final updated = Transaction(
      id: transaction.id,
      accountId: fromAccountId,
      envelopeId: null,
      transactionType: TransactionType.transfer,
      amount: transaction.amount,
      merchantRaw: transaction.merchantRaw,
      merchantNormalized: transaction.merchantNormalized,
      transactionDate: transaction.transactionDate,
      source: transaction.source,
      // Kept, and the reason this stays one row rather than becoming a fresh
      // one: it is all that stops the message being imported again.
      sourceReferenceHash: transaction.sourceReferenceHash,
      confidenceScore: transaction.confidenceScore,
      status: TransactionStatus.confirmed,
      notes: transaction.notes,
      transferToAccountId: toAccountId,
      transferGroupId: transaction.transferGroupId,
      // Dropped. See the paragraph above - this is the whole point of the
      // field-by-field rebuild.
      reportedBalance: null,
      createdAt: transaction.createdAt,
      updatedAt: DateTime.now(),
    );

    await _ref.read(transactionRepositoryProvider).update(updated);
    await _syncAndRefresh({previousEnvelope});
    return updated;
  }

  /// Rewrites an already-recorded transaction as money arriving.
  ///
  /// The correction for a parser that read an inbound message as a charge. Kept
  /// alongside [markAsTransfer] because the review inbox offers the two as one
  /// choice, and rebuilt field by field for the same reason [markAsTransfer]
  /// clears the envelope: income is not spending, and any destination account
  /// left over from a previous reading would make this row move two accounts.
  ///
  /// `reportedBalance` is kept here where [markAsTransfer] drops it, and the
  /// difference is not an inconsistency: this method takes no account and moves
  /// the row nowhere, so the balance still describes the account it was quoted
  /// for. What the two share is the rule that matters - every field decided
  /// explicitly, in one list, rather than inherited by omission.
  Future<Transaction> markAsIncome(Transaction transaction) async {
    final previousEnvelope = transaction.envelopeId;
    final updated = Transaction(
      id: transaction.id,
      accountId: transaction.accountId,
      envelopeId: null,
      transactionType: TransactionType.income,
      amount: transaction.amount,
      merchantRaw: transaction.merchantRaw,
      merchantNormalized: transaction.merchantNormalized,
      transactionDate: transaction.transactionDate,
      source: transaction.source,
      sourceReferenceHash: transaction.sourceReferenceHash,
      confidenceScore: transaction.confidenceScore,
      status: TransactionStatus.confirmed,
      notes: transaction.notes,
      transferToAccountId: null,
      transferGroupId: transaction.transferGroupId,
      reportedBalance: transaction.reportedBalance,
      createdAt: transaction.createdAt,
      updatedAt: DateTime.now(),
    );

    await _ref.read(transactionRepositoryProvider).update(updated);
    await _syncAndRefresh({previousEnvelope});
    return updated;
  }

  /// Edits an existing transaction.
  Future<Transaction> edit(
    Transaction transaction, {
    Money? amount,
    String? merchant,
    DateTime? date,
    String? notes,
  }) async {
    final updated = transaction.copyWith(
      amount: amount == null ? null : _magnitude(amount),
      merchantRaw: merchant?.trim(),
      merchantNormalized: merchant?.trim(),
      transactionDate: date,
      notes: notes,
      updatedAt: DateTime.now(),
    );

    await _ref.read(transactionRepositoryProvider).update(updated);
    await _syncAndRefresh({transaction.envelopeId, updated.envelopeId});
    return updated;
  }

  /// Assigns (or clears) the envelope a transaction is budgeted against.
  ///
  /// Assigning an envelope also confirms the transaction, which is what the
  /// review inbox needs when the user categorizes an imported message.
  ///
  /// Refuses an envelope whose period does not contain the transaction's date -
  /// see [_requireEnvelopeInPeriod].
  Future<Transaction> assignEnvelope(
    Transaction transaction,
    EnvelopeId? envelopeId,
  ) async {
    if (envelopeId != null) {
      await _requireEnvelopeInPeriod(envelopeId, transaction.transactionDate);
    }

    final previous = transaction.envelopeId;

    final updated = envelopeId == null
        ? transaction.clearEnvelope()
        : transaction.copyWith(
            envelopeId: envelopeId,
            status: TransactionStatus.confirmed,
            updatedAt: DateTime.now(),
          );

    await _ref.read(transactionRepositoryProvider).update(updated);
    await _syncAndRefresh({previous, envelopeId});
    return updated;
  }

  /// Assigns an envelope and teaches the categorization engine.
  ///
  /// Recording the confirmation creates or reinforces a learned merchant rule,
  /// so the next import from the same merchant is categorized automatically
  /// instead of landing in the review inbox again.
  Future<Transaction> categorize(
    Transaction transaction,
    EnvelopeId envelopeId, {
    bool remember = true,
  }) async {
    final updated = await assignEnvelope(transaction, envelopeId);

    final merchant = transaction.merchantRaw ?? transaction.merchantNormalized;
    if (remember && merchant != null && merchant.trim().isNotEmpty) {
      await _ref
          .read(categorizationEngineProvider)
          .recordConfirmation(merchant, envelopeId);
    }

    return updated;
  }

  /// Marks a transaction as confirmed.
  Future<void> confirm(TransactionId id) async {
    final updated = await _ref.read(transactionRepositoryProvider).confirm(id);
    await _syncAndRefresh({updated.envelopeId});
  }

  /// Marks a transaction as ignored, excluding it from budgets and insights.
  Future<void> ignore(TransactionId id) async {
    final updated = await _ref.read(transactionRepositoryProvider).ignore(id);
    await _syncAndRefresh({updated.envelopeId});
  }

  /// Permanently deletes a transaction.
  Future<void> delete(Transaction transaction) async {
    await _ref.read(transactionRepositoryProvider).delete(transaction.id);
    await _syncAndRefresh({transaction.envelopeId});
  }

  Future<Transaction> _persist(
    Transaction transaction, {
    required Set<EnvelopeId?> touched,
  }) async {
    await _ref.read(transactionRepositoryProvider).create(transaction);
    await _syncAndRefresh(touched);
    return transaction;
  }

  /// Throws unless [envelopeId] belongs to the period containing [date].
  ///
  /// ## Refuse, not warn
  ///
  /// An envelope belongs to one period and a transaction only spends the period
  /// its own date falls in, so an out-of-period assignment is not a
  /// questionable choice - it is one that cannot take effect.
  /// `EnvelopeSpendSync` will not count the row, so the user would see the
  /// envelope named on the transaction and no change at all in its **Spent**,
  /// with nothing on screen to explain the difference. A warning would leave
  /// that state reachable and merely apologise for it.
  ///
  /// The worse half is what it writes on the way through. Before this check
  /// existed, assigning a January purchase to January's envelope from today's
  /// review inbox rewrote a **closed** period's `spent_amount_minor` - a figure
  /// whose leftover `BudgetCycleService._closeCycle` had already computed,
  /// swept into savings and banked. Re-deriving it months later moves a number
  /// the rollover arithmetic has already spent.
  ///
  /// Reachable only from a caller that built the pair some other way: the review
  /// inbox and the expense form both offer [envelopesForDateProvider] now, which
  /// lists exactly the envelopes this accepts. That is the same arrangement
  /// [markAsTransfer] has with its two-different-accounts rule, and it throws
  /// the same [ArgumentError] - both screens already surface a failed action in
  /// a snackbar.
  ///
  /// ## What it does not refuse
  ///
  /// An envelope naming a period that cannot be read is allowed through, which
  /// is the same answer [countsInEnvelopePeriod] gives a null period at
  /// summation. The check can only refuse what it can prove wrong; blocking on a
  /// failed lookup would leave the user unable to categorize anything, with no
  /// way to tell why. An envelope id that names no envelope is allowed through
  /// too - that is the repository's error to report, not this rule's.
  Future<void> _requireEnvelopeInPeriod(
    EnvelopeId envelopeId,
    DateTime date,
  ) async {
    final envelope =
        await _ref.read(envelopeRepositoryProvider).getById(envelopeId);
    if (envelope == null) return;

    final period = await _ref
        .read(budgetPeriodRepositoryProvider)
        .getById(envelope.budgetPeriodId);
    if (period == null || period.containsDate(date)) return;

    throw ArgumentError.value(
      envelopeId.value,
      'envelopeId',
      'Envelope "${envelope.name}" belongs to ${period.name}, '
          'which does not contain this transaction\'s date',
    );
  }

  /// Amounts are magnitudes; a negative input is a sign convention slip.
  Money _magnitude(Money amount) =>
      amount.minorUnits < 0 ? -amount : amount;

  Future<AccountId> _defaultAccountId() async {
    final accountRepository = _ref.read(accountRepositoryProvider);
    final accounts = await accountRepository.getActive();
    if (accounts.isNotEmpty) return accounts.first.id;
    return (await accountRepository.getCashAccount()).id;
  }

  Future<void> _syncAndRefresh(Set<EnvelopeId?> envelopeIds) async {
    final sync = _ref.read(envelopeSpendSyncProvider);
    await sync.syncAll(envelopeIds.whereType<EnvelopeId>());

    // Every account, not the one this transaction names. A transfer and an ATM
    // withdrawal each move two accounts from a single row - see
    // `AccountBalanceSync.syncEvery`.
    await _ref.read(accountBalanceSyncProvider).syncEvery();

    _ref.invalidate(recentTransactionsProvider);
    _ref.invalidate(needsReviewTransactionsProvider);
    _ref.invalidate(needsReviewCountProvider);
    _ref.invalidate(currentEnvelopesProvider);
    _ref.invalidate(currentMonthSummaryProvider);
    _ref.invalidate(periodSummaryProvider);
    _ref.invalidate(topMerchantsProvider);
    _ref.invalidate(monthlyTrendProvider);
    // The balance the sync above has just rewritten, and with it the unallocated
    // figure derived from it. Without these the account row is correct in the
    // database and stale on screen until something else happens to reload it.
    _ref.invalidate(accountsProvider);
    _ref.invalidate(activeAccountsProvider);
  }
}

/// Provider for transaction write operations.
final transactionActionsProvider =
    Provider<TransactionActions>(TransactionActions.new);
