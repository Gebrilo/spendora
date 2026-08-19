import '../entities/envelope.dart';
import '../value_objects/entity_id.dart';
import '../value_objects/money.dart';

/// Repository interface for Envelope persistence.
abstract class EnvelopeRepository {
  /// Retrieves all envelopes for a budget period.
  Future<List<Envelope>> getByBudgetPeriod(BudgetPeriodId periodId);

  /// Retrieves only active (non-archived) envelopes.
  Future<List<Envelope>> getActiveByBudgetPeriod(BudgetPeriodId periodId);

  /// Retrieves an envelope by ID.
  Future<Envelope?> getById(EnvelopeId id);

  /// Creates a new envelope.
  Future<Envelope> create(Envelope envelope);

  /// Updates an existing envelope.
  Future<Envelope> update(Envelope envelope);

  /// Archives an envelope.
  Future<void> archive(EnvelopeId id);

  /// Unarchives an envelope.
  Future<void> unarchive(EnvelopeId id);

  /// Deletes an envelope (only if no transactions reference it).
  Future<void> delete(EnvelopeId id);

  /// Updates display order for multiple envelopes.
  Future<void> reorder(List<EnvelopeId> orderedIds);

  /// Updates the spent amount for an envelope.
  Future<void> updateSpentAmount(EnvelopeId id, Money amount);

  /// Transfers money between envelopes.
  Future<void> transferMoney({
    required EnvelopeId fromId,
    required EnvelopeId toId,
    required Money amount,
  });

  /// The alert level already announced for an envelope this period.
  ///
  /// 0 = nothing announced, 80 = warned near budget, 100 = warned overspent.
  /// Stored per envelope, and envelopes are per budget period, so this resets
  /// naturally each month.
  Future<int> getAlertLevel(EnvelopeId id);

  /// Records the alert level announced for an envelope.
  Future<void> setAlertLevel(EnvelopeId id, int level);

  /// Watch envelopes for a budget period.
  Stream<List<Envelope>> watchByBudgetPeriod(BudgetPeriodId periodId);

  /// Watch active envelopes for a budget period.
  Stream<List<Envelope>> watchActiveByBudgetPeriod(BudgetPeriodId periodId);
}
