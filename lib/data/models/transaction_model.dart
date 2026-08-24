import '../../domain/entities/transaction.dart';
import '../../domain/enums/currency.dart';
import '../../domain/enums/transaction_source.dart';
import '../../domain/enums/transaction_status.dart';
import '../../domain/enums/transaction_type.dart';
import '../../domain/value_objects/entity_id.dart';
import '../../domain/value_objects/money.dart';

/// Database model for Transaction entity.
class TransactionModel {
  final String id;
  final String accountId;
  final String? envelopeId;
  final String transactionType;
  final int amountMinor;
  final String currency;
  final String? merchantRaw;
  final String? merchantNormalized;
  final String transactionDate;
  final String source;
  final String? sourceReferenceHash;
  final double confidenceScore;
  final String status;
  final String? notes;
  final String? transferToAccountId;

  /// The movement two rows describe between them, or null when this row is a
  /// movement all by itself.
  ///
  /// Nullable and staying nullable: nearly every row belongs to no group, and
  /// every row written before v8 has no such column at all.
  final String? transferGroupId;

  /// The balance the bank stated, in minor units, or null when it stated none.
  ///
  /// Nullable all the way down: a credit-card charge reports an available
  /// limit rather than a balance, and storing that as zero would claim the
  /// account is empty.
  final int? reportedBalanceMinor;

  final String createdAt;
  final String updatedAt;

  const TransactionModel({
    required this.id,
    required this.accountId,
    this.envelopeId,
    required this.transactionType,
    required this.amountMinor,
    required this.currency,
    this.merchantRaw,
    this.merchantNormalized,
    required this.transactionDate,
    required this.source,
    this.sourceReferenceHash,
    required this.confidenceScore,
    required this.status,
    this.notes,
    this.transferToAccountId,
    this.transferGroupId,
    this.reportedBalanceMinor,
    required this.createdAt,
    required this.updatedAt,
  });

  factory TransactionModel.fromMap(Map<String, dynamic> map) {
    return TransactionModel(
      id: map['id'] as String,
      accountId: map['account_id'] as String,
      envelopeId: map['envelope_id'] as String?,
      transactionType: map['transaction_type'] as String,
      amountMinor: map['amount_minor'] as int,
      currency: map['currency'] as String,
      merchantRaw: map['merchant_raw'] as String?,
      merchantNormalized: map['merchant_normalized'] as String?,
      transactionDate: map['transaction_date'] as String,
      source: map['source'] as String,
      sourceReferenceHash: map['source_reference_hash'] as String?,
      confidenceScore: (map['confidence_score'] as num).toDouble(),
      status: map['status'] as String,
      notes: map['notes'] as String?,
      transferToAccountId: map['transfer_to_account_id'] as String?,
      // `as String?` for the reason below: the column arrived in v8, so it is
      // absent from the map for any row read out of a database opened before
      // the upgrade ran, and absent reads as null rather than as an error.
      transferGroupId: map['transfer_group_id'] as String?,
      // `as int?` rather than a cast through num: the column is INTEGER and
      // absent on any row written before v4, so null is a real value here.
      reportedBalanceMinor: map['reported_balance_minor'] as int?,
      createdAt: map['created_at'] as String,
      updatedAt: map['updated_at'] as String,
    );
  }

  factory TransactionModel.fromEntity(Transaction entity) {
    return TransactionModel(
      id: entity.id.value,
      accountId: entity.accountId.value,
      envelopeId: entity.envelopeId?.value,
      transactionType: entity.transactionType.name,
      amountMinor: entity.amount.minorUnits,
      currency: entity.amount.currency.code,
      merchantRaw: entity.merchantRaw,
      merchantNormalized: entity.merchantNormalized,
      transactionDate: entity.transactionDate.toIso8601String(),
      source: entity.source.name,
      sourceReferenceHash: entity.sourceReferenceHash,
      confidenceScore: entity.confidenceScore,
      status: entity.status.name,
      notes: entity.notes,
      transferToAccountId: entity.transferToAccountId?.value,
      transferGroupId: entity.transferGroupId,
      reportedBalanceMinor: entity.reportedBalance?.minorUnits,
      createdAt: entity.createdAt.toIso8601String(),
      updatedAt: entity.updatedAt.toIso8601String(),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'account_id': accountId,
      'envelope_id': envelopeId,
      'transaction_type': transactionType,
      'amount_minor': amountMinor,
      'currency': currency,
      'merchant_raw': merchantRaw,
      'merchant_normalized': merchantNormalized,
      'transaction_date': transactionDate,
      'source': source,
      'source_reference_hash': sourceReferenceHash,
      'confidence_score': confidenceScore,
      'status': status,
      'notes': notes,
      'transfer_to_account_id': transferToAccountId,
      // Written even when null. `toMap` feeds an INSERT, and a column left out
      // of one keeps whatever the row already held, so omitting it would make
      // ungrouping a row impossible.
      'transfer_group_id': transferGroupId,
      'reported_balance_minor': reportedBalanceMinor,
      'created_at': createdAt,
      'updated_at': updatedAt,
    };
  }

  Transaction toEntity() {
    final currencyEnum = Currency.fromCode(currency) ?? Currency.egp;
    return Transaction(
      id: TransactionId(id),
      accountId: AccountId(accountId),
      envelopeId: envelopeId != null ? EnvelopeId(envelopeId!) : null,
      transactionType: TransactionType.values.firstWhere(
        (t) => t.name == transactionType,
        orElse: () => TransactionType.unknown,
      ),
      amount: Money.fromMinor(amountMinor, currencyEnum),
      merchantRaw: merchantRaw,
      merchantNormalized: merchantNormalized,
      transactionDate: DateTime.parse(transactionDate),
      source: TransactionSource.values.firstWhere(
        (s) => s.name == source,
        orElse: () => TransactionSource.manual,
      ),
      sourceReferenceHash: sourceReferenceHash,
      confidenceScore: confidenceScore,
      status: TransactionStatus.values.firstWhere(
        (s) => s.name == status,
        orElse: () => TransactionStatus.needsReview,
      ),
      notes: notes,
      transferToAccountId: transferToAccountId != null
          ? AccountId(transferToAccountId!)
          : null,
      // No wrapping: a group is not an entity and has no id type of its own.
      transferGroupId: transferGroupId,
      // The row's own currency, not a default: the balance the bank reported
      // is denominated in whatever the transaction was.
      reportedBalance: reportedBalanceMinor == null
          ? null
          : Money.fromMinor(reportedBalanceMinor!, currencyEnum),
      createdAt: DateTime.parse(createdAt),
      updatedAt: DateTime.parse(updatedAt),
    );
  }
}
