import '../entities/transaction.dart';
import '../enums/transaction_status.dart';
import '../value_objects/entity_id.dart';

/// Filter criteria for transaction queries.
class TransactionFilter {
  final AccountId? accountId;
  final EnvelopeId? envelopeId;
  final TransactionStatus? status;
  final DateTime? startDate;
  final DateTime? endDate;
  final String? merchantSearch;
  final int? limit;
  final int? offset;

  const TransactionFilter({
    this.accountId,
    this.envelopeId,
    this.status,
    this.startDate,
    this.endDate,
    this.merchantSearch,
    this.limit,
    this.offset,
  });

  TransactionFilter copyWith({
    AccountId? accountId,
    EnvelopeId? envelopeId,
    TransactionStatus? status,
    DateTime? startDate,
    DateTime? endDate,
    String? merchantSearch,
    int? limit,
    int? offset,
  }) {
    return TransactionFilter(
      accountId: accountId ?? this.accountId,
      envelopeId: envelopeId ?? this.envelopeId,
      status: status ?? this.status,
      startDate: startDate ?? this.startDate,
      endDate: endDate ?? this.endDate,
      merchantSearch: merchantSearch ?? this.merchantSearch,
      limit: limit ?? this.limit,
      offset: offset ?? this.offset,
    );
  }
}

/// Repository interface for Transaction persistence.
abstract class TransactionRepository {
  /// Retrieves transactions matching the filter criteria.
  Future<List<Transaction>> getFiltered(TransactionFilter filter);

  /// Retrieves all transactions for an account.
  Future<List<Transaction>> getByAccount(AccountId accountId);

  /// How many transactions are recorded against [accountId].
  ///
  /// Counts every row, ignored ones included, because the question this
  /// answers is "what would deleting this account destroy?" - and an ignored
  /// transaction is still a row the `transactions -> accounts` foreign key
  /// refuses to orphan.
  Future<int> countByAccount(AccountId accountId);

  /// Every transaction that moves money in or out of [accountId].
  ///
  /// Wider than [getByAccount] by exactly one case: a transfer or an ATM
  /// withdrawal is stored as a single row against the account the money *left*,
  /// naming its destination only in `transfer_to_account_id`. To the receiving
  /// account that row is money arriving, and there is no second row to find it
  /// by - so a balance derived from [getByAccount] alone would show cash
  /// withdrawn from a bank as having vanished.
  ///
  /// Ignored rows are returned rather than filtered here: `AccountBalanceSync`
  /// is where that policy lives, alongside the sign rules it belongs with.
  Future<List<Transaction>> getAffectingAccount(AccountId accountId);

  /// Retrieves all transactions for an envelope.
  Future<List<Transaction>> getByEnvelope(EnvelopeId envelopeId);

  /// Retrieves transactions needing review.
  Future<List<Transaction>> getNeedsReview();

  /// Retrieves a transaction by ID.
  Future<Transaction?> getById(TransactionId id);

  /// Checks if a transaction with the given hash already exists.
  Future<bool> existsByHash(String sourceReferenceHash);

  /// Retrieves a transaction by its source reference hash.
  Future<Transaction?> findByHash(String sourceReferenceHash);

  /// Retrieves transactions within a date range (inclusive).
  Future<List<Transaction>> getByDateRange(DateTime startDate, DateTime endDate);

  /// The newest transaction on [accountId] whose message stated a balance.
  ///
  /// Null when no transaction on the account has one - a fresh account, or one
  /// whose only imports were credit-card charges, which report an available
  /// limit rather than a balance.
  ///
  /// "Newest" is by [Transaction.transactionDate], not by insertion order:
  /// messages arrive out of order, because a backfill scan reads an inbox
  /// oldest-first and a pasted message can be months old. Reading the bank's
  /// latest word this way makes the account balance order-independent and
  /// self-correcting, where accumulating deltas would carry every missed or
  /// duplicated message forward forever.
  ///
  /// Ignored transactions are excluded: the user has said that row is not
  /// theirs, so the balance it quoted is not evidence about their account.
  Future<Transaction?> latestWithReportedBalance(AccountId accountId);

  /// Creates a new transaction.
  Future<Transaction> create(Transaction transaction);

  /// Updates an existing transaction.
  Future<Transaction> update(Transaction transaction);

  /// Confirms a transaction (changes status to confirmed).
  Future<Transaction> confirm(TransactionId id);

  /// Ignores a transaction (changes status to ignored).
  Future<Transaction> ignore(TransactionId id);

  /// Deletes a transaction.
  Future<void> delete(TransactionId id);

  /// Gets the count of transactions needing review.
  Future<int> getNeedsReviewCount();

  /// Watch transactions matching the filter criteria.
  Stream<List<Transaction>> watchFiltered(TransactionFilter filter);

  /// Watch transactions needing review.
  Stream<List<Transaction>> watchNeedsReview();

  /// Watch the count of transactions needing review.
  Stream<int> watchNeedsReviewCount();
}
