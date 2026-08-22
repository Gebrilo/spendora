import '../entities/budget_period.dart';
import '../value_objects/entity_id.dart';

/// Repository interface for BudgetPeriod persistence.
abstract class BudgetPeriodRepository {
  /// Retrieves all budget periods, ordered by start date descending.
  Future<List<BudgetPeriod>> getAll();

  /// Retrieves the current budget period, creating it if none exists.
  ///
  /// [firstDayOfMonth] is the cycle day the period should be built on when one
  /// has to be created. It does not re-cut an existing period: advancing the
  /// budget when a cycle ends, and re-aligning it when the cycle day changes,
  /// both belong to `BudgetCycleService`, which owns the envelope consequences.
  Future<BudgetPeriod> getCurrent({int firstDayOfMonth = 1});

  /// Retrieves a budget period by ID.
  Future<BudgetPeriod?> getById(BudgetPeriodId id);

  /// Retrieves the budget period containing a specific date.
  Future<BudgetPeriod?> getByDate(DateTime date);

  /// Creates a new budget period.
  Future<BudgetPeriod> create(BudgetPeriod period);

  /// Creates the next budget period based on current settings.
  Future<BudgetPeriod> createNext({int firstDayOfMonth = 1});

  /// Sets a period as the current period.
  Future<void> setCurrent(BudgetPeriodId id);

  /// Watch all budget periods.
  Stream<List<BudgetPeriod>> watchAll();

  /// Watch the current budget period.
  Stream<BudgetPeriod> watchCurrent();
}
