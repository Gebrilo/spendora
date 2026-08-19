import '../../domain/entities/budget_period.dart';
import '../../domain/value_objects/entity_id.dart';

/// Database model for BudgetPeriod entity.
class BudgetPeriodModel {
  final String id;
  final String startDate;
  final String endDate;
  final String name;
  final int isCurrent;
  final String createdAt;

  const BudgetPeriodModel({
    required this.id,
    required this.startDate,
    required this.endDate,
    required this.name,
    required this.isCurrent,
    required this.createdAt,
  });

  factory BudgetPeriodModel.fromMap(Map<String, dynamic> map) {
    return BudgetPeriodModel(
      id: map['id'] as String,
      startDate: map['start_date'] as String,
      endDate: map['end_date'] as String,
      name: map['name'] as String,
      isCurrent: map['is_current'] as int,
      createdAt: map['created_at'] as String,
    );
  }

  factory BudgetPeriodModel.fromEntity(BudgetPeriod entity) {
    return BudgetPeriodModel(
      id: entity.id.value,
      startDate: entity.startDate.toIso8601String(),
      endDate: entity.endDate.toIso8601String(),
      name: entity.name,
      isCurrent: entity.isCurrent ? 1 : 0,
      createdAt: entity.createdAt.toIso8601String(),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'start_date': startDate,
      'end_date': endDate,
      'name': name,
      'is_current': isCurrent,
      'created_at': createdAt,
    };
  }

  BudgetPeriod toEntity() {
    return BudgetPeriod(
      id: BudgetPeriodId(id),
      startDate: DateTime.parse(startDate),
      endDate: DateTime.parse(endDate),
      name: name,
      isCurrent: isCurrent == 1,
      createdAt: DateTime.parse(createdAt),
    );
  }
}
