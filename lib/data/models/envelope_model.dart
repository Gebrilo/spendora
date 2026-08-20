import '../../domain/entities/envelope.dart';
import '../../domain/enums/currency.dart';
import '../../domain/enums/envelope_kind.dart';
import '../../domain/enums/rollover_mode.dart';
import '../../domain/value_objects/entity_id.dart';
import '../../domain/value_objects/money.dart';

/// Database model for Envelope entity.
class EnvelopeModel {
  final String id;
  final String name;
  final String icon;
  final String? colorToken;

  /// `EnvelopeKind.name`, defaulting to spending.
  ///
  /// Defaulted rather than required so a map assembled without the v3 columns
  /// - an older row read mid-upgrade, or a fixture in a test - still produces
  /// the pre-v3 behaviour instead of throwing.
  final String kind;

  /// Savings goal in minor units, or null when there is no goal.
  final int? targetAmountMinor;

  final String budgetPeriodId;
  final int allocatedAmountMinor;
  final int spentAmountMinor;
  final String currency;
  final String rolloverMode;
  final int rolloverAmountMinor;
  final int isArchived;
  final int displayOrder;
  final String createdAt;
  final String updatedAt;

  const EnvelopeModel({
    required this.id,
    required this.name,
    required this.icon,
    this.colorToken,
    this.kind = 'spending',
    this.targetAmountMinor,
    required this.budgetPeriodId,
    required this.allocatedAmountMinor,
    required this.spentAmountMinor,
    required this.currency,
    required this.rolloverMode,
    required this.rolloverAmountMinor,
    required this.isArchived,
    required this.displayOrder,
    required this.createdAt,
    required this.updatedAt,
  });

  factory EnvelopeModel.fromMap(Map<String, dynamic> map) {
    return EnvelopeModel(
      id: map['id'] as String,
      name: map['name'] as String,
      icon: map['icon'] as String,
      colorToken: map['color_token'] as String?,
      kind: map['kind'] as String? ?? EnvelopeKind.spending.name,
      targetAmountMinor: (map['target_amount_minor'] as num?)?.toInt(),
      budgetPeriodId: map['budget_period_id'] as String,
      allocatedAmountMinor: map['allocated_amount_minor'] as int,
      spentAmountMinor: map['spent_amount_minor'] as int,
      currency: map['currency'] as String,
      rolloverMode: map['rollover_mode'] as String,
      rolloverAmountMinor: map['rollover_amount_minor'] as int,
      isArchived: map['is_archived'] as int,
      displayOrder: map['display_order'] as int,
      createdAt: map['created_at'] as String,
      updatedAt: map['updated_at'] as String,
    );
  }

  factory EnvelopeModel.fromEntity(Envelope entity) {
    return EnvelopeModel(
      id: entity.id.value,
      name: entity.name,
      icon: entity.icon,
      colorToken: entity.colorToken,
      kind: entity.kind.name,
      targetAmountMinor: entity.targetAmount?.minorUnits,
      budgetPeriodId: entity.budgetPeriodId.value,
      allocatedAmountMinor: entity.allocatedAmount.minorUnits,
      spentAmountMinor: entity.spentAmount.minorUnits,
      currency: entity.allocatedAmount.currency.code,
      rolloverMode: entity.rolloverMode.name,
      rolloverAmountMinor: entity.rolloverAmount.minorUnits,
      isArchived: entity.isArchived ? 1 : 0,
      displayOrder: entity.displayOrder,
      createdAt: entity.createdAt.toIso8601String(),
      updatedAt: entity.updatedAt.toIso8601String(),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'name': name,
      'icon': icon,
      'color_token': colorToken,
      'kind': kind,
      'target_amount_minor': targetAmountMinor,
      'budget_period_id': budgetPeriodId,
      'allocated_amount_minor': allocatedAmountMinor,
      'spent_amount_minor': spentAmountMinor,
      'currency': currency,
      'rollover_mode': rolloverMode,
      'rollover_amount_minor': rolloverAmountMinor,
      'is_archived': isArchived,
      'display_order': displayOrder,
      'created_at': createdAt,
      'updated_at': updatedAt,
    };
  }

  Envelope toEntity() {
    final currencyEnum = Currency.fromCode(currency) ?? Currency.egp;
    return Envelope(
      id: EnvelopeId(id),
      name: name,
      icon: icon,
      colorToken: colorToken,
      kind: EnvelopeKind.fromName(kind),
      targetAmount: targetAmountMinor == null
          ? null
          : Money.fromMinor(targetAmountMinor!, currencyEnum),
      budgetPeriodId: BudgetPeriodId(budgetPeriodId),
      allocatedAmount: Money.fromMinor(allocatedAmountMinor, currencyEnum),
      spentAmount: Money.fromMinor(spentAmountMinor, currencyEnum),
      rolloverMode: RolloverMode.values.firstWhere(
        (r) => r.name == rolloverMode,
        orElse: () => RolloverMode.positiveOnly,
      ),
      rolloverAmount: Money.fromMinor(rolloverAmountMinor, currencyEnum),
      isArchived: isArchived == 1,
      displayOrder: displayOrder,
      createdAt: DateTime.parse(createdAt),
      updatedAt: DateTime.parse(updatedAt),
    );
  }
}
