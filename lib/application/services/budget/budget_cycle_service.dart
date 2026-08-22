import '../../../domain/entities/budget_period.dart';
import '../../../domain/entities/envelope.dart';
import '../../../domain/repositories/budget_period_repository.dart';
import '../../../domain/repositories/envelope_repository.dart';
import '../../../domain/repositories/user_preferences_repository.dart';
import '../../../domain/value_objects/entity_id.dart';
import '../../../domain/value_objects/money.dart';

/// Keeps the budget on the user's own cycle, and closes each cycle when it ends.
///
/// Two things were missing before this existed, and they compounded. Nothing
/// ever advanced the budget period: `getCurrent` returned whichever row was
/// flagged current with no regard for the date, and nothing called `createNext`
/// or `setCurrent`, so the period created on first launch stayed current
/// forever - envelopes accumulated spending indefinitely and never reset. And
/// nothing read `UserPreferences.firstDayOfBudgetMonth`, so every period was a
/// calendar month even though the field, its column and its default were all
/// already in place.
///
/// A budget month that starts on the 1st is the wrong shape for someone paid on
/// the 26th: for the first three weeks of every cycle their envelopes describe
/// money that has already been spent.
class BudgetCycleService {
  final BudgetPeriodRepository _periodRepository;
  final EnvelopeRepository _envelopeRepository;
  final UserPreferencesRepository _preferencesRepository;

  /// Guards against an unbounded catch-up. A database left untouched for years
  /// should still open: 120 periods is ten years of monthly cycles, past which
  /// the intermediate periods are of no interest and the sweep would be
  /// inventing history.
  static const _maxCatchUpPeriods = 120;

  BudgetCycleService({
    required BudgetPeriodRepository periodRepository,
    required EnvelopeRepository envelopeRepository,
    required UserPreferencesRepository preferencesRepository,
  })  : _periodRepository = periodRepository,
        _envelopeRepository = envelopeRepository,
        _preferencesRepository = preferencesRepository;

  /// The budget period that contains [now], bringing the budget up to date first.
  ///
  /// Idempotent: calling it twice in one cycle does nothing the second time, so
  /// it is safe on every app start and before every import. That matters because
  /// it is the only thing that advances a period, and a sweep that ran twice
  /// would move the same money into savings twice.
  Future<BudgetPeriod> ensureCurrentPeriod({DateTime? now}) async {
    final today = now ?? DateTime.now();
    final preferences = await _preferencesRepository.get();
    final cycleDay = preferences.firstDayOfBudgetMonth;

    final expected = BudgetPeriod.containing(today, firstDayOfMonth: cycleDay);
    final stored = await _periodRepository.getCurrent(firstDayOfMonth: cycleDay);

    // Boundaries, not merely "does it contain today". A stored period can hold
    // today and still be the wrong period: a calendar month contains the 22nd of
    // August, but on a 26th cycle the month being spent started on the 26th of
    // July. Comparing boundaries is what makes a change to the cycle day take
    // effect when the user makes it, rather than silently waiting for the old
    // period to expire.
    if (stored.startDate == expected.startDate &&
        stored.endDate == expected.endDate) {
      return stored;
    }

    // A period with the right boundaries may already exist - the budget was
    // advanced on an earlier run and something else took the current flag, or the
    // cycle day was moved back to a value used before. Adopt it rather than
    // creating a second period over the same days, which would split one month's
    // envelopes across two ids. Only an exact-boundary match counts; a period
    // that merely overlaps today is the one we are moving away from.
    final existing = await _periodRepository.getByDate(today);
    if (existing != null && existing.startDate == expected.startDate) {
      await _periodRepository.setCurrent(existing.id);
      return existing.copyWith(isCurrent: true);
    }

    // Two different situations reach this point, and only one is a cycle ending.
    //
    // If the expected period starts after the stored one ended, the cycle really
    // has finished and the money should be closed out - once per boundary
    // crossed, so a budget left for three months banks three months of
    // leftovers rather than one.
    //
    // If the two overlap, the cycle *day* was changed mid-period. The stored
    // period is not wrong about the past, only about its boundaries, so the
    // envelopes move across untouched: sweeping here would bank the leftovers of
    // a month that has not finished. The expected period is created directly
    // rather than walked to, because stepping a calendar period forward by one
    // cycle overshoots - from the 1st of August, the next 26th-cycle period
    // starts on the 26th of September, skipping the 26th of August entirely.
    if (!expected.startDate.isAfter(stored.endDate)) {
      final created = await _periodRepository.create(expected);
      await _moveEnvelopes(from: stored, to: created);
      await _periodRepository.setCurrent(created.id);
      return created;
    }

    var period = stored;
    var guard = 0;
    while (!period.containsDate(today) && guard++ < _maxCatchUpPeriods) {
      final created =
          await _periodRepository.create(period.next(firstDayOfMonth: cycleDay));
      await _closeCycle(
        from: period,
        to: created,
        sweepTargetId: preferences.sweepTargetEnvelopeId,
      );
      period = created;
    }

    await _periodRepository.setCurrent(period.id);
    return period;
  }

  /// Ends a cycle: carries the envelopes into [to] and banks what was not spent.
  ///
  /// Every spending envelope restarts at exactly its allocation, and whatever it
  /// had left goes to the savings envelope the user nominated. An envelope that
  /// was overspent contributes nothing rather than a negative: the user asked for
  /// leftovers to be banked, not for one envelope's overspend to eat another's
  /// underspend.
  ///
  /// A savings envelope keeps its balance. `savedAmount` is the same arithmetic
  /// as `availableAmount`, so carrying the old balance in as rollover and
  /// re-applying the monthly allocation is what makes a savings envelope
  /// accumulate rather than reset.
  Future<void> _closeCycle({
    required BudgetPeriod from,
    required BudgetPeriod to,
    required String? sweepTargetId,
  }) async {
    final envelopes = await _envelopeRepository.getByBudgetPeriod(from.id);
    if (envelopes.isEmpty) return;

    final currency = envelopes.first.allocatedAmount.currency;
    var sweptMinor = 0;

    for (final envelope in envelopes) {
      if (envelope.isSavings) continue;
      final leftover = envelope.availableAmount;
      if (leftover.isPositive) sweptMinor += leftover.minorUnits;
    }

    final swept = Money.fromMinor(sweptMinor, currency);
    final target = _resolveSweepTarget(envelopes, sweepTargetId);

    for (final envelope in envelopes) {
      final isTarget = target != null && envelope.id == target.id;
      final carriedBalance = envelope.isSavings
          ? envelope.savedAmount
          : Money.zero(currency);

      await _envelopeRepository.create(
        _clone(
          envelope,
          periodId: to.id,
          // Spending: nothing carried, the leftover has gone to savings.
          // Savings: the whole balance, plus anything swept in if this is the
          // nominated target.
          rollover: isTarget ? carriedBalance + swept : carriedBalance,
        ),
      );
    }
  }

  /// Carries envelopes into [to] unchanged, balances and spending included.
  ///
  /// Used when the cycle day changed rather than the cycle ending: the same
  /// month's money, described by different boundaries.
  Future<void> _moveEnvelopes({
    required BudgetPeriod from,
    required BudgetPeriod to,
  }) async {
    final envelopes = await _envelopeRepository.getByBudgetPeriod(from.id);
    for (final envelope in envelopes) {
      await _envelopeRepository.create(
        _clone(
          envelope,
          periodId: to.id,
          rollover: envelope.rolloverAmount,
          spent: envelope.spentAmount,
        ),
      );
    }
  }

  /// The nominated savings envelope in [envelopes], or null.
  ///
  /// Returns null when no target is set, when the id names an envelope that has
  /// since been deleted or archived, or when it names something that is not a
  /// savings envelope. In each case the sweep is skipped rather than guessed:
  /// moving real money into an envelope the user did not choose is worse than
  /// leaving it where it is.
  Envelope? _resolveSweepTarget(List<Envelope> envelopes, String? targetId) {
    if (targetId == null) return null;
    for (final envelope in envelopes) {
      if (envelope.id.value == targetId &&
          envelope.isSavings &&
          !envelope.isArchived) {
        return envelope;
      }
    }
    return null;
  }

  Envelope _clone(
    Envelope source, {
    required BudgetPeriodId periodId,
    required Money rollover,
    Money? spent,
  }) {
    final now = DateTime.now();
    return Envelope(
      id: EnvelopeId.generate(),
      name: source.name,
      icon: source.icon,
      colorToken: source.colorToken,
      kind: source.kind,
      targetAmount: source.targetAmount,
      budgetPeriodId: periodId,
      allocatedAmount: source.allocatedAmount,
      spentAmount: spent ?? Money.zero(source.allocatedAmount.currency),
      rolloverMode: source.rolloverMode,
      rolloverAmount: rollover,
      isArchived: source.isArchived,
      displayOrder: source.displayOrder,
      createdAt: now,
      updatedAt: now,
    );
  }
}
