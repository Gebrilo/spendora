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
  Future<Transaction> addExpense({
    required Money amount,
    required String merchant,
    required DateTime date,
    EnvelopeId? envelopeId,
    TransactionType type = TransactionType.purchase,
    String? notes,
  }) async {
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
    final updated = transaction.clearEnvelope().copyWith(
          accountId: fromAccountId,
          transactionType: TransactionType.transfer,
          transferToAccountId: toAccountId,
          status: TransactionStatus.confirmed,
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
  Future<Transaction> assignEnvelope(
    Transaction transaction,
    EnvelopeId? envelopeId,
  ) async {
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
