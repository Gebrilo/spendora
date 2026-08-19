import 'package:equatable/equatable.dart';
import '../value_objects/value_objects.dart';

/// Represents a split of a transaction across multiple envelopes.
///
/// When a single transaction needs to be allocated to multiple
/// categories (e.g., a grocery store purchase that includes
/// household items), splits allow accurate categorization.
class TransactionSplit extends Equatable {
  /// Unique identifier
  final TransactionSplitId id;

  /// The parent transaction being split
  final TransactionId transactionId;

  /// The envelope this portion is allocated to
  final EnvelopeId envelopeId;

  /// The amount allocated to this envelope
  final Money amount;

  /// Optional description for this split
  final String? description;

  /// When the split was created
  final DateTime createdAt;

  const TransactionSplit({
    required this.id,
    required this.transactionId,
    required this.envelopeId,
    required this.amount,
    this.description,
    required this.createdAt,
  });

  /// Creates a new transaction split.
  factory TransactionSplit.create({
    required TransactionId transactionId,
    required EnvelopeId envelopeId,
    required Money amount,
    String? description,
  }) {
    return TransactionSplit(
      id: TransactionSplitId.generate(),
      transactionId: transactionId,
      envelopeId: envelopeId,
      amount: amount,
      description: description,
      createdAt: DateTime.now(),
    );
  }

  /// Creates a copy with updated fields.
  TransactionSplit copyWith({
    EnvelopeId? envelopeId,
    Money? amount,
    String? description,
  }) {
    return TransactionSplit(
      id: id,
      transactionId: transactionId,
      envelopeId: envelopeId ?? this.envelopeId,
      amount: amount ?? this.amount,
      description: description ?? this.description,
      createdAt: createdAt,
    );
  }

  @override
  List<Object?> get props => [id, transactionId, envelopeId, amount, description, createdAt];
}

/// Helper for validating transaction splits.
extension TransactionSplitListExtension on List<TransactionSplit> {
  /// Total amount across all splits.
  Money get totalAmount {
    if (isEmpty) {
      throw StateError('Cannot calculate total of empty splits');
    }
    return map((s) => s.amount).reduce((a, b) => a + b);
  }

  /// Validates that splits sum to the expected total.
  bool validateTotal(Money expectedTotal) {
    if (isEmpty) return false;
    return totalAmount == expectedTotal;
  }
}
