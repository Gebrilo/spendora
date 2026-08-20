import 'package:equatable/equatable.dart';
import '../enums/currency.dart';
import '../value_objects/value_objects.dart';

/// Represents a savings goal that the user is working towards.
///
/// **SUPERSEDED — do not build on this.**
///
/// Savings goals are modelled as envelopes with `EnvelopeKind.savings` and an
/// `Envelope.targetAmount`, which is what the user asked for: the goal lives
/// in the same list as the budgets rather than in a parallel feature.
///
/// This entity and `SavingsGoalRepository` were never implemented past the
/// domain layer - no data model, no repository implementation, no UI, and
/// nothing anywhere writes the `savings_goals` table - so nothing is lost by
/// leaving them here unused. They are kept only so the history of the schema
/// stays readable next to the still-present table. Extend `Envelope` instead.
class SavingsGoal extends Equatable {
  /// Unique identifier
  final SavingsGoalId id;

  /// User-defined name
  final String name;

  /// Icon identifier (Material icon name)
  final String icon;

  /// Optional color theme token
  final String? colorToken;

  /// Target amount to save
  final Money targetAmount;

  /// Current amount saved
  final Money currentAmount;

  /// Optional target date
  final DateTime? targetDate;

  /// Optional linked account (e.g., savings account)
  final AccountId? linkedAccountId;

  /// Optional linked envelope for automatic contributions
  final EnvelopeId? linkedEnvelopeId;

  /// Whether this goal is achieved
  final bool isAchieved;

  /// Whether this goal is archived
  final bool isArchived;

  /// Display order in lists
  final int displayOrder;

  /// When the goal was created
  final DateTime createdAt;

  /// When the goal was last modified
  final DateTime updatedAt;

  const SavingsGoal({
    required this.id,
    required this.name,
    required this.icon,
    this.colorToken,
    required this.targetAmount,
    required this.currentAmount,
    this.targetDate,
    this.linkedAccountId,
    this.linkedEnvelopeId,
    this.isAchieved = false,
    this.isArchived = false,
    this.displayOrder = 0,
    required this.createdAt,
    required this.updatedAt,
  });

  /// Creates a new savings goal.
  factory SavingsGoal.create({
    required String name,
    required String icon,
    required Money targetAmount,
    Money? currentAmount,
    DateTime? targetDate,
    AccountId? linkedAccountId,
    EnvelopeId? linkedEnvelopeId,
    String? colorToken,
    int displayOrder = 0,
  }) {
    final now = DateTime.now();
    return SavingsGoal(
      id: SavingsGoalId.generate(),
      name: name,
      icon: icon,
      colorToken: colorToken,
      targetAmount: targetAmount,
      currentAmount: currentAmount ?? Money.zero(targetAmount.currency),
      targetDate: targetDate,
      linkedAccountId: linkedAccountId,
      linkedEnvelopeId: linkedEnvelopeId,
      isAchieved: false,
      isArchived: false,
      displayOrder: displayOrder,
      createdAt: now,
      updatedAt: now,
    );
  }

  /// Amount remaining to reach the goal.
  Money get remainingAmount {
    final remaining = targetAmount - currentAmount;
    return remaining.isNegative ? Money.zero(targetAmount.currency) : remaining;
  }

  /// Progress towards the goal (0.0 to 1.0+).
  double get progress {
    if (targetAmount.isZero) return 0;
    return currentAmount.minorUnits / targetAmount.minorUnits;
  }

  /// Progress as a percentage (0 to 100+).
  double get progressPercentage => progress * 100;

  /// Whether the goal has been reached.
  bool get isReached => currentAmount >= targetAmount;

  /// Currency of this goal.
  Currency get currency => targetAmount.currency;

  /// Whether a target date is set.
  bool get hasTargetDate => targetDate != null;

  /// Days until target date (null if no target date).
  int? get daysUntilTarget {
    if (targetDate == null) return null;
    final now = DateTime.now();
    if (targetDate!.isBefore(now)) return 0;
    return targetDate!.difference(now).inDays;
  }

  /// Whether the target date has passed.
  bool get isOverdue {
    if (targetDate == null) return false;
    return DateTime.now().isAfter(targetDate!) && !isReached;
  }

  /// Monthly savings needed to reach goal by target date.
  Money? get monthlyAmountNeeded {
    if (targetDate == null || isReached) return null;
    final days = daysUntilTarget;
    if (days == null || days <= 0) return remainingAmount;
    final months = days / 30.0;
    if (months < 1) return remainingAmount;
    return remainingAmount / months;
  }

  /// Creates a copy with updated fields.
  SavingsGoal copyWith({
    String? name,
    String? icon,
    String? colorToken,
    Money? targetAmount,
    Money? currentAmount,
    DateTime? targetDate,
    AccountId? linkedAccountId,
    EnvelopeId? linkedEnvelopeId,
    bool? isAchieved,
    bool? isArchived,
    int? displayOrder,
    DateTime? updatedAt,
  }) {
    return SavingsGoal(
      id: id,
      name: name ?? this.name,
      icon: icon ?? this.icon,
      colorToken: colorToken ?? this.colorToken,
      targetAmount: targetAmount ?? this.targetAmount,
      currentAmount: currentAmount ?? this.currentAmount,
      targetDate: targetDate ?? this.targetDate,
      linkedAccountId: linkedAccountId ?? this.linkedAccountId,
      linkedEnvelopeId: linkedEnvelopeId ?? this.linkedEnvelopeId,
      isAchieved: isAchieved ?? this.isAchieved,
      isArchived: isArchived ?? this.isArchived,
      displayOrder: displayOrder ?? this.displayOrder,
      createdAt: createdAt,
      updatedAt: updatedAt ?? DateTime.now(),
    );
  }

  /// Adds a contribution to the goal.
  SavingsGoal addContribution(Money amount) {
    final newAmount = currentAmount + amount;
    return copyWith(
      currentAmount: newAmount,
      isAchieved: newAmount >= targetAmount,
    );
  }

  /// Withdraws from the goal.
  SavingsGoal withdraw(Money amount) {
    final newAmount = currentAmount - amount;
    return copyWith(
      currentAmount: newAmount.isNegative ? Money.zero(currency) : newAmount,
      isAchieved: false,
    );
  }

  @override
  List<Object?> get props => [
        id,
        name,
        icon,
        colorToken,
        targetAmount,
        currentAmount,
        targetDate,
        linkedAccountId,
        linkedEnvelopeId,
        isAchieved,
        isArchived,
        displayOrder,
        createdAt,
        updatedAt,
      ];
}

/// Default savings goals to suggest during onboarding.
class DefaultSavingsGoals {
  static const List<({String name, String icon})> suggestions = [
    (name: 'Emergency Fund', icon: 'shield'),
    (name: 'Vacation', icon: 'flight'),
    (name: 'New Car', icon: 'directions_car'),
    (name: 'House Down Payment', icon: 'house'),
    (name: 'Education', icon: 'school'),
    (name: 'Wedding', icon: 'favorite'),
    (name: 'Retirement', icon: 'elderly'),
    (name: 'Electronics', icon: 'devices'),
  ];
}
