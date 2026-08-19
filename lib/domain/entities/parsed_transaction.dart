import 'package:equatable/equatable.dart';

import '../enums/currency.dart';
import '../enums/message_classification.dart';
import '../enums/transaction_source.dart';
import '../enums/transaction_type.dart';
import '../value_objects/money.dart';

/// Result of parsing a bank message.
///
/// Contains all extracted information before it becomes
/// a full Transaction entity.
class ParsedTransaction extends Equatable {
  /// Type of transaction detected.
  final TransactionType type;

  /// Transaction amount.
  final Money amount;

  /// Raw merchant name from message.
  final String? merchantRaw;

  /// Transaction date/time.
  final DateTime transactionDate;

  /// Last 4 digits of card if present.
  final String? cardSuffix;

  /// Reference number if present.
  final String? referenceNumber;

  /// Account balance after transaction if present.
  final Money? balanceAfter;

  /// Confidence score for this parse (0.0 to 1.0).
  final double confidence;

  /// Source of the original message.
  final TransactionSource source;

  /// Hash for deduplication.
  final String sourceHash;

  /// Bank identifier (e.g., "CIB").
  final String bankId;

  /// Additional metadata from parsing.
  final Map<String, String> metadata;

  const ParsedTransaction({
    required this.type,
    required this.amount,
    this.merchantRaw,
    required this.transactionDate,
    this.cardSuffix,
    this.referenceNumber,
    this.balanceAfter,
    required this.confidence,
    required this.source,
    required this.sourceHash,
    required this.bankId,
    this.metadata = const {},
  });

  /// Whether this is a high-confidence parse.
  bool get isHighConfidence => confidence >= 0.90;

  /// Whether this needs user review.
  bool get needsReview => confidence < 0.90;

  /// Currency of the transaction.
  Currency get currency => amount.currency;

  @override
  List<Object?> get props => [
        type,
        amount,
        merchantRaw,
        transactionDate,
        cardSuffix,
        referenceNumber,
        balanceAfter,
        confidence,
        source,
        sourceHash,
        bankId,
        metadata,
      ];
}

/// Result when a message cannot be parsed as a financial transaction.
class ParseFailure extends Equatable {
  /// Reason for the failure.
  final ParseFailureReason reason;

  /// Optional message explaining the failure.
  final String? message;

  const ParseFailure({
    required this.reason,
    this.message,
  });

  @override
  List<Object?> get props => [reason, message];
}

/// Reasons why parsing might fail.
enum ParseFailureReason {
  /// Message is from an unsupported bank.
  unsupportedBank,

  /// Message is not financial (promotional, OTP, etc.).
  notFinancial,

  /// Message format not recognized.
  unrecognizedFormat,

  /// Required data missing from message.
  missingData,

  /// Parser encountered an error.
  parserError,
}

/// Union type for parse results.
sealed class ParseResult {}

class ParseSuccess extends ParseResult {
  final ParsedTransaction transaction;

  /// What the parser decided this message was before extracting fields.
  ///
  /// Carried rather than recomputed: a parser has to classify a message to
  /// know how to parse it, and callers that care *which* kind of transaction
  /// arrived - salary notifications, for one - would otherwise re-derive the
  /// same fact from the same body and risk drifting from the parser's answer.
  final MessageClassification classification;

  ParseSuccess(this.transaction, this.classification);
}

class ParseSkipped extends ParseResult {
  final ParseFailure failure;
  ParseSkipped(this.failure);
}
