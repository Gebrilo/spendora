import '../entities/savings_goal.dart';
import '../value_objects/entity_id.dart';
import '../value_objects/money.dart';

/// Repository interface for SavingsGoal persistence.
///
/// **SUPERSEDED and unimplemented** — see the note on `SavingsGoal`. Savings
/// goals are envelopes with `EnvelopeKind.savings`; nothing implements this
/// interface and nothing should.
abstract class SavingsGoalRepository {
  /// Retrieves all savings goals, ordered by displayOrder.
  Future<List<SavingsGoal>> getAll();

  /// Retrieves only active (non-archived) goals.
  Future<List<SavingsGoal>> getActive();

  /// Retrieves a savings goal by ID.
  Future<SavingsGoal?> getById(SavingsGoalId id);

  /// Creates a new savings goal.
  Future<SavingsGoal> create(SavingsGoal goal);

  /// Updates an existing savings goal.
  Future<SavingsGoal> update(SavingsGoal goal);

  /// Adds a contribution to a goal.
  Future<SavingsGoal> addContribution(SavingsGoalId id, Money amount);

  /// Withdraws from a goal.
  Future<SavingsGoal> withdraw(SavingsGoalId id, Money amount);

  /// Archives a savings goal.
  Future<void> archive(SavingsGoalId id);

  /// Deletes a savings goal.
  Future<void> delete(SavingsGoalId id);

  /// Updates display order for multiple goals.
  Future<void> reorder(List<SavingsGoalId> orderedIds);

  /// Watch all savings goals.
  Stream<List<SavingsGoal>> watchAll();

  /// Watch active savings goals.
  Stream<List<SavingsGoal>> watchActive();
}
