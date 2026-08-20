import 'package:equatable/equatable.dart';
import '../enums/enums.dart';
import '../value_objects/value_objects.dart';

/// Represents a budget envelope.
///
/// Envelopes are the core of envelope budgeting - money is allocated
/// to envelopes, and spending is tracked against those allocations.
///
/// ## Two kinds, running in opposite directions
///
/// [EnvelopeKind.spending] is the classic envelope: allocate a budget, spend
/// it down, and reaching 100% means trouble. [EnvelopeKind.savings] inverts
/// that - money goes *in* and stays there until it is needed, and reaching
/// 100% of [targetAmount] means the goal was met.
///
/// The two share one row and one entity because they share almost all of the
/// mechanics; what differs is which figures are meaningful:
///
/// | | spending | savings |
/// |---|---|---|
/// | headline figure | [availableAmount] (left to spend) | [savedAmount] (put by) |
/// | progress | [usedPercentage] of [totalBudget] | [goalPercentage] of [targetAmount] |
/// | 100% means | overspent | goal reached |
/// | budget alerts | yes | never - see [EnvelopeKind.usesSpendingAlerts] |
///
/// [savedAmount] is deliberately the same arithmetic as [availableAmount]:
/// what is *in* a savings envelope is what was put in (allocation, rollover,
/// and income transactions assigned to it) minus what has been taken back out.
/// Nothing extra is persisted to hold the balance.
class Envelope extends Equatable {
  /// Unique identifier
  final EnvelopeId id;

  /// User-defined name
  final String name;

  /// Icon identifier (Material icon name)
  final String icon;

  /// Optional color theme token
  final String? colorToken;

  /// Whether this envelope is spent down or saved into.
  final EnvelopeKind kind;

  /// The goal for a savings envelope, or null when there is no target.
  ///
  /// Always null for [EnvelopeKind.spending]: a spending envelope's target is
  /// its allocation. Only read through [goalPercentage], [isGoalReached] and
  /// [remainingToGoal], which all cope with it being absent.
  final Money? targetAmount;

  /// The budget period this envelope belongs to
  final BudgetPeriodId budgetPeriodId;

  /// Amount allocated to this envelope for the period
  final Money allocatedAmount;

  /// Amount spent from this envelope (cached)
  final Money spentAmount;

  /// How unspent money rolls over
  final RolloverMode rolloverMode;

  /// Amount rolled over from previous period
  final Money rolloverAmount;

  /// Whether this envelope is archived
  final bool isArchived;

  /// Display order in lists
  final int displayOrder;

  /// When the envelope was created
  final DateTime createdAt;

  /// When the envelope was last modified
  final DateTime updatedAt;

  const Envelope({
    required this.id,
    required this.name,
    required this.icon,
    this.colorToken,
    this.kind = EnvelopeKind.spending,
    this.targetAmount,
    required this.budgetPeriodId,
    required this.allocatedAmount,
    required this.spentAmount,
    required this.rolloverMode,
    required this.rolloverAmount,
    this.isArchived = false,
    this.displayOrder = 0,
    required this.createdAt,
    required this.updatedAt,
  });

  /// Creates a new envelope with default values.
  factory Envelope.create({
    required String name,
    required String icon,
    required BudgetPeriodId budgetPeriodId,
    Money? allocatedAmount,
    Currency currency = Currency.egp,
    String? colorToken,
    EnvelopeKind kind = EnvelopeKind.spending,
    Money? targetAmount,
    RolloverMode rolloverMode = RolloverMode.positiveOnly,
    int displayOrder = 0,
  }) {
    final now = DateTime.now();
    return Envelope(
      id: EnvelopeId.generate(),
      name: name,
      icon: icon,
      colorToken: colorToken,
      kind: kind,
      // A goal on a spending envelope would be a figure nothing reads, so it
      // is dropped here rather than stored and quietly ignored.
      targetAmount: kind.isSavings ? targetAmount : null,
      budgetPeriodId: budgetPeriodId,
      allocatedAmount: allocatedAmount ?? Money.zero(currency),
      spentAmount: Money.zero(currency),
      rolloverMode: rolloverMode,
      rolloverAmount: Money.zero(currency),
      isArchived: false,
      displayOrder: displayOrder,
      createdAt: now,
      updatedAt: now,
    );
  }

  /// Available amount (allocated + rollover - spent)
  Money get availableAmount => allocatedAmount + rolloverAmount - spentAmount;

  /// Total budget for this period (allocated + rollover)
  Money get totalBudget => allocatedAmount + rolloverAmount;

  /// Percentage of budget used (0-100+, can exceed 100 if overspent)
  ///
  /// This is the *spending* figure and the one the budget alert thresholds are
  /// read against. For [EnvelopeKind.savings] it measures how much of the pot
  /// has been withdrawn again, which is not what a saver wants alerting on -
  /// see [goalPercentage] for the figure that counts up towards the target,
  /// and [EnvelopeKind.usesSpendingAlerts] for how the alerts are held off.
  double get usedPercentage {
    if (totalBudget.isZero) return 0;
    return (spentAmount.minorUnits / totalBudget.minorUnits) * 100;
  }

  /// Whether this envelope is overspent
  bool get isOverspent => spentAmount > totalBudget;

  /// Whether this envelope has available funds
  bool get hasAvailableFunds => availableAmount.isPositive;

  /// Currency of this envelope (derived from allocated amount)
  Currency get currency => allocatedAmount.currency;

  // -------------------------------------------------------------------------
  // Savings goals
  // -------------------------------------------------------------------------

  /// Whether this envelope accumulates towards a goal rather than being spent.
  bool get isSavings => kind.isSavings;

  /// Money currently sitting in a savings envelope.
  ///
  /// The same arithmetic as [availableAmount] - what went in, less what came
  /// back out - under the name that makes sense for a pot you save into.
  /// Contributions reach it two ways: an allocation (or a transfer from
  /// another envelope), and income transactions assigned to the envelope,
  /// which `EnvelopeSpendSync` counts as negative spend for this kind.
  Money get savedAmount => availableAmount;

  /// Whether a goal has been set and is worth measuring against.
  ///
  /// A zero target is treated as no target: dividing by it would give an
  /// infinite percentage, and "saved 100% of nothing" is not a goal met.
  bool get hasGoal {
    final target = targetAmount;
    return isSavings && target != null && target.isPositive;
  }

  /// Progress towards [targetAmount], 0-100+, or 0 when there is no goal.
  ///
  /// This is *not* [usedPercentage] and the two must not be conflated. This
  /// one counts up as money arrives and 100 is success; [usedPercentage]
  /// counts up as money leaves and 100 is an overspend. Feeding this figure
  /// to the budget alert evaluator would announce an overspend the moment a
  /// goal was reached.
  double get goalPercentage {
    if (!hasGoal) return 0;
    return (savedAmount.minorUnits / targetAmount!.minorUnits) * 100;
  }

  /// Whether the savings goal has been reached.
  bool get isGoalReached => hasGoal && savedAmount >= targetAmount!;

  /// Still to save before the goal is met; zero once it is reached.
  Money get remainingToGoal {
    if (!hasGoal) return Money.zero(currency);
    final remaining = targetAmount! - savedAmount;
    return remaining.isNegative ? Money.zero(currency) : remaining;
  }

  /// Creates a copy with updated fields.
  Envelope copyWith({
    String? name,
    String? icon,
    String? colorToken,
    EnvelopeKind? kind,
    Money? targetAmount,
    BudgetPeriodId? budgetPeriodId,
    Money? allocatedAmount,
    Money? spentAmount,
    RolloverMode? rolloverMode,
    Money? rolloverAmount,
    bool? isArchived,
    int? displayOrder,
    DateTime? updatedAt,
  }) {
    final nextKind = kind ?? this.kind;
    return Envelope(
      id: id,
      name: name ?? this.name,
      icon: icon ?? this.icon,
      colorToken: colorToken ?? this.colorToken,
      kind: nextKind,
      // Switching a savings envelope back to spending drops its goal rather
      // than leaving a stale target on a row where nothing reads it - and,
      // worse, where switching back would silently resurrect it.
      targetAmount:
          nextKind.isSavings ? (targetAmount ?? this.targetAmount) : null,
      budgetPeriodId: budgetPeriodId ?? this.budgetPeriodId,
      allocatedAmount: allocatedAmount ?? this.allocatedAmount,
      spentAmount: spentAmount ?? this.spentAmount,
      rolloverMode: rolloverMode ?? this.rolloverMode,
      rolloverAmount: rolloverAmount ?? this.rolloverAmount,
      isArchived: isArchived ?? this.isArchived,
      displayOrder: displayOrder ?? this.displayOrder,
      createdAt: createdAt,
      updatedAt: updatedAt ?? DateTime.now(),
    );
  }

  @override
  List<Object?> get props => [
        id,
        name,
        icon,
        colorToken,
        kind,
        targetAmount,
        budgetPeriodId,
        allocatedAmount,
        spentAmount,
        rolloverMode,
        rolloverAmount,
        isArchived,
        displayOrder,
        createdAt,
        updatedAt,
      ];
}

/// Default envelopes provided during onboarding.
class DefaultEnvelopes {
  static const List<({String name, String icon})> defaults = [
    (name: 'Groceries', icon: 'shopping_cart'),
    (name: 'Fuel', icon: 'local_gas_station'),
    (name: 'Dining', icon: 'restaurant'),
    (name: 'Bills', icon: 'receipt_long'),
    (name: 'Home', icon: 'home'),
    (name: 'Car', icon: 'directions_car'),
    (name: 'Family', icon: 'family_restroom'),
    (name: 'Medical', icon: 'local_hospital'),
    (name: 'Shopping', icon: 'shopping_bag'),
    (name: 'Entertainment', icon: 'movie'),
    (name: 'Emergency', icon: 'warning'),
    (name: 'Savings', icon: 'savings'),
  ];
}
