import 'package:equatable/equatable.dart';
import '../enums/enums.dart';
import '../value_objects/value_objects.dart';

/// Represents a budget envelope for categorizing spending.
///
/// Envelopes are the core of envelope budgeting - money is allocated
/// to envelopes, and spending is tracked against those allocations.
class Envelope extends Equatable {
  /// Unique identifier
  final EnvelopeId id;

  /// User-defined name
  final String name;

  /// Icon identifier (Material icon name)
  final String icon;

  /// Optional color theme token
  final String? colorToken;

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
    RolloverMode rolloverMode = RolloverMode.positiveOnly,
    int displayOrder = 0,
  }) {
    final now = DateTime.now();
    return Envelope(
      id: EnvelopeId.generate(),
      name: name,
      icon: icon,
      colorToken: colorToken,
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

  /// Creates a copy with updated fields.
  Envelope copyWith({
    String? name,
    String? icon,
    String? colorToken,
    BudgetPeriodId? budgetPeriodId,
    Money? allocatedAmount,
    Money? spentAmount,
    RolloverMode? rolloverMode,
    Money? rolloverAmount,
    bool? isArchived,
    int? displayOrder,
    DateTime? updatedAt,
  }) {
    return Envelope(
      id: id,
      name: name ?? this.name,
      icon: icon ?? this.icon,
      colorToken: colorToken ?? this.colorToken,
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
