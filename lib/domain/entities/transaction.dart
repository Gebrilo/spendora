import 'package:equatable/equatable.dart';
import '../enums/enums.dart';
import '../value_objects/value_objects.dart';

/// Represents a financial transaction.
///
/// Transactions are the fundamental records of money movement.
/// They can be automatically parsed from bank messages or manually entered.
class Transaction extends Equatable {
  /// Unique identifier
  final TransactionId id;

  /// Account this transaction belongs to
  final AccountId accountId;

  /// Envelope this transaction is categorized to (nullable for transfers/unassigned)
  final EnvelopeId? envelopeId;

  /// Type of transaction
  final TransactionType transactionType;

  /// How much money moved, as an unsigned magnitude for every type whose
  /// direction is implied by its kind.
  ///
  /// A E£250 purchase and E£250 of income both store 25000; the sign is not in
  /// this field but in [TransactionType.direction], and [signedAmount] applies
  /// it.
  ///
  /// **`adjustment` is the exception, and the sign of this field is the only
  /// thing that carries its direction.** A manual adjustment is the one type
  /// whose direction cannot be read off its kind - it exists precisely to move
  /// a balance in whichever direction the ledger failed to explain - so it is
  /// declared `TransactionDirection.neutral` and [signedAmount] returns this
  /// value unchanged. A downward correction is therefore stored *negative*, and
  /// there is nowhere else to put that information.
  ///
  /// The consequence for anyone touching amounts: do not normalise an
  /// `adjustment` to a positive figure on the way in, and do not read it back
  /// through `.abs` when deriving a balance. Either turns every downward
  /// correction into an upward one, and the symptom is a balance that walks
  /// further away from the bank's figure each time the user tries to correct
  /// it - in the wrong direction, by twice the adjustment.
  ///
  /// `unknown` is neutral too, but it is not an exception in practice: an
  /// unclassified row is a magnitude a parser read out of a message, so it
  /// arrives positive like the rest.
  final Money amount;

  /// Raw merchant name from source
  final String? merchantRaw;

  /// Normalized merchant name for display
  final String? merchantNormalized;

  /// When the transaction occurred
  final DateTime transactionDate;

  /// How the transaction was created
  final TransactionSource source;

  /// Hash for deduplication (based on normalized source data)
  final String? sourceReferenceHash;

  /// Confidence score for auto-categorization (0.0 to 1.0)
  final double confidenceScore;

  /// Current status
  final TransactionStatus status;

  /// User notes
  final String? notes;

  /// For transfers: destination account
  final AccountId? transferToAccountId;

  /// The movement this row is one description of, when two banks described the
  /// same movement and something recognised them as the same one.
  ///
  /// Null on nearly every row, and that is the normal state: a purchase belongs
  /// to no group, and a transfer the user entered by hand is already a single
  /// row that names both ends in [accountId] and [transferToAccountId].
  ///
  /// It exists because one real transfer produces *two* SMS - one from the bank
  /// the money left, one from the bank it reached - and deduplication by
  /// [sourceReferenceHash] cannot see that they are the same event: the two
  /// messages have different text, from different senders. Left unlinked they
  /// are an outflow and an unrelated inflow, and the destination account is
  /// credited twice. Rows sharing a group id are one movement, and analytics
  /// must count it once - see `collapseTransferGroups` in
  /// `application/services/budget/transfer_linker.dart`.
  ///
  /// An opaque string rather than a typed id: a group is not an entity, has no
  /// row of its own, and is only ever compared for equality.
  final String? transferGroupId;

  /// The account balance the bank stated in the message this came from.
  ///
  /// Null whenever the message stated none, which is the common case: a
  /// credit-card charge reports the remaining *limit*, which is headroom to
  /// borrow rather than money held, and is deliberately not stored here. Only
  /// a figure the bank called a balance lands in this field.
  ///
  /// This is what the bank said at the moment the message was sent, not a
  /// derived running total, so it is only meaningful alongside
  /// [transactionDate]: an older message carries an older truth.
  final Money? reportedBalance;

  /// When the record was created
  final DateTime createdAt;

  /// When the record was last modified
  final DateTime updatedAt;

  const Transaction({
    required this.id,
    required this.accountId,
    this.envelopeId,
    required this.transactionType,
    required this.amount,
    this.merchantRaw,
    this.merchantNormalized,
    required this.transactionDate,
    required this.source,
    this.sourceReferenceHash,
    this.confidenceScore = 1.0,
    required this.status,
    this.notes,
    this.transferToAccountId,
    this.transferGroupId,
    this.reportedBalance,
    required this.createdAt,
    required this.updatedAt,
  });

  /// Creates a new expense transaction.
  factory Transaction.expense({
    required AccountId accountId,
    required EnvelopeId envelopeId,
    required Money amount,
    String? merchantRaw,
    String? merchantNormalized,
    required DateTime transactionDate,
    TransactionSource source = TransactionSource.manual,
    String? sourceReferenceHash,
    double confidenceScore = 1.0,
    TransactionStatus status = TransactionStatus.confirmed,
    String? notes,
  }) {
    final now = DateTime.now();
    return Transaction(
      id: TransactionId.generate(),
      accountId: accountId,
      envelopeId: envelopeId,
      transactionType: TransactionType.purchase,
      amount: amount,
      merchantRaw: merchantRaw,
      merchantNormalized: merchantNormalized,
      transactionDate: transactionDate,
      source: source,
      sourceReferenceHash: sourceReferenceHash,
      confidenceScore: confidenceScore,
      status: status,
      notes: notes,
      createdAt: now,
      updatedAt: now,
    );
  }

  /// Creates a new income transaction.
  factory Transaction.income({
    required AccountId accountId,
    required Money amount,
    String? merchantRaw,
    String? merchantNormalized,
    required DateTime transactionDate,
    TransactionSource source = TransactionSource.manual,
    String? sourceReferenceHash,
    double confidenceScore = 1.0,
    TransactionStatus status = TransactionStatus.confirmed,
    String? notes,
  }) {
    final now = DateTime.now();
    return Transaction(
      id: TransactionId.generate(),
      accountId: accountId,
      envelopeId: null,
      transactionType: TransactionType.income,
      amount: amount,
      merchantRaw: merchantRaw,
      merchantNormalized: merchantNormalized,
      transactionDate: transactionDate,
      source: source,
      sourceReferenceHash: sourceReferenceHash,
      confidenceScore: confidenceScore,
      status: status,
      notes: notes,
      createdAt: now,
      updatedAt: now,
    );
  }

  /// Creates an ATM withdrawal transaction.
  factory Transaction.atmWithdrawal({
    required AccountId fromAccountId,
    required AccountId toAccountId,
    required Money amount,
    required DateTime transactionDate,
    TransactionSource source = TransactionSource.manual,
    String? sourceReferenceHash,
    double confidenceScore = 1.0,
    TransactionStatus status = TransactionStatus.confirmed,
    String? notes,
  }) {
    final now = DateTime.now();
    return Transaction(
      id: TransactionId.generate(),
      accountId: fromAccountId,
      envelopeId: null,
      transactionType: TransactionType.atmWithdrawal,
      amount: amount,
      merchantRaw: 'ATM',
      merchantNormalized: 'ATM Withdrawal',
      transactionDate: transactionDate,
      source: source,
      sourceReferenceHash: sourceReferenceHash,
      confidenceScore: confidenceScore,
      status: status,
      notes: notes,
      transferToAccountId: toAccountId,
      createdAt: now,
      updatedAt: now,
    );
  }

  /// Creates a transfer transaction.
  factory Transaction.transfer({
    required AccountId fromAccountId,
    required AccountId toAccountId,
    required Money amount,
    required DateTime transactionDate,
    TransactionSource source = TransactionSource.manual,
    String? notes,
  }) {
    final now = DateTime.now();
    return Transaction(
      id: TransactionId.generate(),
      accountId: fromAccountId,
      envelopeId: null,
      transactionType: TransactionType.transfer,
      amount: amount,
      merchantNormalized: 'Transfer',
      transactionDate: transactionDate,
      source: source,
      confidenceScore: 1.0,
      status: TransactionStatus.confirmed,
      notes: notes,
      transferToAccountId: toAccountId,
      createdAt: now,
      updatedAt: now,
    );
  }

  /// Whether this is an expense transaction
  bool get isExpense => transactionType.isExpense;

  /// Whether this is an income transaction
  bool get isIncome => transactionType.isIncome;

  /// Whether this is a transfer
  bool get isTransfer => transactionType.isTransfer;

  /// Whether this transaction affects envelope spending
  bool get affectsEnvelope => transactionType.affectsEnvelopeSpending && envelopeId != null;

  /// Whether this transaction needs user review
  bool get needsReview => status == TransactionStatus.needsReview;

  /// Whether this transaction is confirmed
  bool get isConfirmed => status == TransactionStatus.confirmed;

  /// Merchant name for display (normalized or raw)
  String get displayMerchant => merchantNormalized ?? merchantRaw ?? transactionType.displayName;

  /// Signed amount: negative for money leaving this account, positive for money
  /// arriving.
  ///
  /// The sign comes from [TransactionType.direction] for every type that
  /// declares one. The neutral types - `adjustment` and `unknown` - declare
  /// none, and this returns [amount] exactly as stored, sign included. That is
  /// not a gap: for an `adjustment` the stored sign *is* the direction the user
  /// asked for, and forcing a sign on it here would silently flip every
  /// downward correction. See [amount].
  Money get signedAmount {
    switch (transactionType.direction) {
      case TransactionDirection.outflow:
        return -amount;
      case TransactionDirection.inflow:
        return amount;
      case TransactionDirection.transfer:
        // A withdrawal or an outgoing transfer is stored as one row against the
        // account it left; any destination is only referenced by
        // transferToAccountId, and no counterpart row exists. Rendering it
        // unsigned made every withdrawal read as income in the list.
        return -amount;
      case TransactionDirection.neutral:
        return amount;
    }
  }

  /// Whether confidence is high enough for auto-processing
  bool get isHighConfidence => confidenceScore >= 0.90;

  /// Whether confidence is medium (needs review but likely correct)
  bool get isMediumConfidence => confidenceScore >= 0.60 && confidenceScore < 0.90;

  /// Whether confidence is low (requires confirmation)
  bool get isLowConfidence => confidenceScore < 0.60;

  /// Creates a copy with updated fields.
  Transaction copyWith({
    AccountId? accountId,
    EnvelopeId? envelopeId,
    TransactionType? transactionType,
    Money? amount,
    String? merchantRaw,
    String? merchantNormalized,
    DateTime? transactionDate,
    TransactionSource? source,
    String? sourceReferenceHash,
    double? confidenceScore,
    TransactionStatus? status,
    String? notes,
    AccountId? transferToAccountId,
    String? transferGroupId,
    Money? reportedBalance,
    DateTime? updatedAt,
  }) {
    return Transaction(
      id: id,
      accountId: accountId ?? this.accountId,
      envelopeId: envelopeId ?? this.envelopeId,
      transactionType: transactionType ?? this.transactionType,
      amount: amount ?? this.amount,
      merchantRaw: merchantRaw ?? this.merchantRaw,
      merchantNormalized: merchantNormalized ?? this.merchantNormalized,
      transactionDate: transactionDate ?? this.transactionDate,
      source: source ?? this.source,
      sourceReferenceHash: sourceReferenceHash ?? this.sourceReferenceHash,
      confidenceScore: confidenceScore ?? this.confidenceScore,
      status: status ?? this.status,
      notes: notes ?? this.notes,
      transferToAccountId: transferToAccountId ?? this.transferToAccountId,
      transferGroupId: transferGroupId ?? this.transferGroupId,
      reportedBalance: reportedBalance ?? this.reportedBalance,
      createdAt: createdAt,
      updatedAt: updatedAt ?? DateTime.now(),
    );
  }

  /// Creates a copy with envelope removed (for clearing assignment).
  Transaction clearEnvelope() {
    return Transaction(
      id: id,
      accountId: accountId,
      envelopeId: null,
      transactionType: transactionType,
      amount: amount,
      merchantRaw: merchantRaw,
      merchantNormalized: merchantNormalized,
      transactionDate: transactionDate,
      source: source,
      sourceReferenceHash: sourceReferenceHash,
      confidenceScore: confidenceScore,
      status: status,
      notes: notes,
      transferToAccountId: transferToAccountId,
      transferGroupId: transferGroupId,
      // Rebuilt field by field rather than via copyWith, so a field left out
      // here is silently dropped: clearing a category would have thrown away
      // the balance the bank reported, and with it the account reconciliation
      // in MessageIngestionService that reads it.
      reportedBalance: reportedBalance,
      createdAt: createdAt,
      updatedAt: DateTime.now(),
    );
  }

  @override
  List<Object?> get props => [
        id,
        accountId,
        envelopeId,
        transactionType,
        amount,
        merchantRaw,
        merchantNormalized,
        transactionDate,
        source,
        sourceReferenceHash,
        confidenceScore,
        status,
        notes,
        transferToAccountId,
        transferGroupId,
        reportedBalance,
        createdAt,
        updatedAt,
      ];
}
