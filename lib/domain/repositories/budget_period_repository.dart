import '../entities/budget_period.dart';
import '../value_objects/entity_id.dart';

/// Repository interface for BudgetPeriod persistence.
abstract class BudgetPeriodRepository {
  /// Retrieves all budget periods, ordered by start date descending.
  Future<List<BudgetPeriod>> getAll();

  /// Retrieves the current budget period (creates if not exists).
  Future<BudgetPeriod> getCurrent();

  /// Retrieves a budget period by ID.
  Future<BudgetPeriod?> getById(BudgetPeriodId id);

  /// Retrieves the budget period containing a specific date.
  Future<BudgetPeriod?> getByDate(DateTime date);

  /// Creates a new budget period.
  Future<BudgetPeriod> create(BudgetPeriod period);

  /// Creates the next budget period based on current settings.
  Future<BudgetPeriod> createNext();

  /// Sets a period as the current period.
  Future<void> setCurrent(BudgetPeriodId id);

  /// Watch all budget periods.
  Stream<List<BudgetPeriod>> watchAll();

  /// Watch the current budget period.
  Stream<BudgetPeriod> watchCurrent();
}
