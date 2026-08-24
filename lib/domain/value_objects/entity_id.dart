import 'package:equatable/equatable.dart';
import 'package:uuid/uuid.dart';

const _uuid = Uuid();

/// Base class for type-safe entity identifiers.
///
/// Using typed IDs prevents accidentally passing an AccountId
/// where an EnvelopeId is expected.
abstract class EntityId extends Equatable {
  final String value;

  const EntityId(this.value);

  @override
  List<Object?> get props => [value];

  @override
  String toString() => value;
}

/// Unique identifier for Account entities.
class AccountId extends EntityId {
  const AccountId(super.value);

  factory AccountId.generate() => AccountId(_uuid.v4());
}

/// Unique identifier for Envelope entities.
class EnvelopeId extends EntityId {
  const EnvelopeId(super.value);

  factory EnvelopeId.generate() => EnvelopeId(_uuid.v4());
}

/// Unique identifier for BudgetPeriod entities.
class BudgetPeriodId extends EntityId {
  const BudgetPeriodId(super.value);

  factory BudgetPeriodId.generate() => BudgetPeriodId(_uuid.v4());
}

/// Unique identifier for Transaction entities.
class TransactionId extends EntityId {
  const TransactionId(super.value);

  factory TransactionId.generate() => TransactionId(_uuid.v4());
}

/// Unique identifier for SavingsGoal entities.
class SavingsGoalId extends EntityId {
  const SavingsGoalId(super.value);

  factory SavingsGoalId.generate() => SavingsGoalId(_uuid.v4());
}

/// Unique identifier for MerchantRule entities.
class MerchantRuleId extends EntityId {
  const MerchantRuleId(super.value);

  factory MerchantRuleId.generate() => MerchantRuleId(_uuid.v4());
}

/// Unique identifier for TransactionSplit entities.
class TransactionSplitId extends EntityId {
  const TransactionSplitId(super.value);

  factory TransactionSplitId.generate() => TransactionSplitId(_uuid.v4());
}

/// Unique identifier for Card entities.
class CardId extends EntityId {
  const CardId(super.value);

  factory CardId.generate() => CardId(_uuid.v4());
}
