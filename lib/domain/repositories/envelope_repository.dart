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
  /// The value is a fixed *tier marker*, not a percentage: 0 = nothing
  /// announced, 80 = warned nearing budget, 100 = warned overspent. Those
  /// three constants are the whole domain of the column.
  ///
  /// The tiers are deliberately independent of the user's configurable
  /// `envelopeWarnPercent` (clamped 50-95, default 80). A user who warns at
  /// 70% still stores 80 when that warning fires, so callers test the tier
  /// (`level >= 80`) and never compare the stored value against the
  /// configured percentage. This keeps the meaning of a stored value stable
  /// when the threshold is changed mid-period: an already-announced warning
  /// stays announced rather than replaying at the new percentage.
  ///
  /// Stored per envelope, and envelopes are per budget period, so this resets
  /// naturally each month because a new period gets new envelope rows. If
  /// rollover is ever implemented by repointing existing rows at the new
  /// period instead of inserting new ones, this column must be reset there.
  ///
  /// Returns 0 for an unknown envelope: something that does not exist has
  /// announced nothing.
  Future<int> getAlertLevel(EnvelopeId id);

  /// Records the alert level announced for an envelope.
  ///
  /// [level] is a tier marker as documented on [getAlertLevel] - one of 0, 80
  /// or 100 - not the user's configured warn percentage.
  Future<void> setAlertLevel(EnvelopeId id, int level);

  /// Watch envelopes for a budget period.
  Stream<List<Envelope>> watchByBudgetPeriod(BudgetPeriodId periodId);

  /// Watch active envelopes for a budget period.
  Stream<List<Envelope>> watchActiveByBudgetPeriod(BudgetPeriodId periodId);
}
