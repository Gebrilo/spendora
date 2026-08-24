import '../../../domain/entities/budget_period.dart';
import '../../../domain/entities/envelope.dart';
import '../../../domain/enums/currency.dart';
import '../../../domain/repositories/account_repository.dart';
import '../../../domain/repositories/budget_period_repository.dart';
import '../../../domain/repositories/envelope_repository.dart';
import '../../../domain/repositories/user_preferences_repository.dart';
import '../../../domain/value_objects/entity_id.dart';
import '../../../domain/value_objects/money.dart';
import 'unallocated_money.dart';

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

  /// Read only to work out the unallocated pool at a cycle close.
  ///
  /// Required, with no default. A service that had been handed no accounts
  /// would compute a null pool and silently sweep the leftovers alone - the
  /// close would look like it worked and would quietly leave the user's spare
  /// money unbanked, cycle after cycle. An optional parameter turns "somebody
  /// forgot an argument at one construction site" into that. A compile error
  /// is the cheaper failure.
  final AccountRepository _accountRepository;

  /// Guards against an unbounded catch-up. A database left untouched for years
  /// should still open: 120 periods is ten years of monthly cycles, past which
  /// the intermediate periods are of no interest and the sweep would be
  /// inventing history.
  static const _maxCatchUpPeriods = 120;

  /// Private field formals, so the callsite names stay `periodRepository` and
  /// friends while `prefer_initializing_formals` is satisfied - adding a fourth
  /// hand-assigned field would otherwise have added a fourth copy of that
  /// lint.
  BudgetCycleService({
    required this._periodRepository,
    required this._envelopeRepository,
    required this._preferencesRepository,
    required this._accountRepository,
  });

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
      await _moveEnvelopes(
        from: stored,
        to: created,
        sweepTargetId: preferences.sweepTargetEnvelopeId,
      );
      await _periodRepository.setCurrent(created.id);
      return created;
    }

    // Carried between passes rather than re-read from [preferences], which is a
    // snapshot taken before the loop started. Each close clones the nominated
    // envelope under a new id, so a loop that handed every pass the same
    // starting id would resolve a target at the first boundary and nothing at
    // any of the others - see [_closeCycle] on why the id has to move.
    var sweepTargetId = preferences.sweepTargetEnvelopeId;
    var period = stored;
    var guard = 0;
    while (!period.containsDate(today) && guard++ < _maxCatchUpPeriods) {
      final created =
          await _periodRepository.create(period.next(firstDayOfMonth: cycleDay));
      // Null means this close resolved no target, which is not a reason to
      // forget the one we have.
      //
      // Not because a later boundary will resolve it - usually it cannot.
      // Measured: nominate a target, archive it, close, un-archive the clone,
      // close again, and the series is [0, 0]. Once a close has cloned without
      // resolving, every later period holds only fresh ids, so the stored one
      // can never match again. The exception is the `envelopes.isEmpty`
      // early return below, which clones nothing and does leave the id usable.
      //
      // It is kept because the alternatives are worse: clearing it silently
      // discards a choice the user made in Settings, and guessing a
      // replacement moves real money into an envelope they did not nominate.
      // A stale id is at least visible - `_SweepTargetTile` renders "Not set"
      // when it matches no current savings envelope, so the user can re-pick.
      sweepTargetId = await _closeCycle(
            from: period,
            to: created,
            sweepTargetId: sweepTargetId,
          ) ??
          sweepTargetId;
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
  ///
  /// ## The unallocated pool is banked too
  ///
  /// Leftovers are only half of it. Money that was never put in an envelope at
  /// all - `accounts − envelopes`, what Home shows as *Left to budget* - is
  /// banked in the same movement, so that after a close every pound in the
  /// accounts is claimed by something. Without it, a user who budgets less than
  /// they earn watches the surplus sit in the current account forever while the
  /// app reports it as spare month after month.
  ///
  /// The figure comes from [deriveUnallocatedMoney], which is also what
  /// `unallocatedMoneyProvider` calls: the amount banked and the amount Home
  /// promised are the same number, computed once.
  ///
  /// ### It must be the same list the leftover loop used
  ///
  /// [EnvelopeRepository.archive] sets `is_archived` and nothing else, so an
  /// archived envelope keeps its allocation, rollover and spend, and that
  /// balance is still inside the account balance. The loop above iterates the
  /// archive-inclusive `getByBudgetPeriod`, and so already sweeps archived
  /// envelopes' leftovers. The pool has to subtract over that same list or the
  /// two terms stop being disjoint:
  ///
  /// | pool computed from | pool | leftovers | banked |
  /// |---|---|---|---|
  /// | `getByBudgetPeriod` | 7,000 | 3,000 | **10,000** |
  /// | `getActiveByBudgetPeriod` | 8,000 | 3,000 | **11,000** |
  ///
  /// (10,000 in the account, an active envelope holding 2,000, an archived one
  /// holding 1,000.) The second banks a thousand the account does not have and
  /// opens the next cycle a thousand short. Home reads the active list and does
  /// report an archived balance as spare; that is a known inconsistency over
  /// there, and not the reference for what is banked here.
  ///
  /// ### Before the reset, not after
  ///
  /// The pool is read from the *closing* period's envelopes, above the clone
  /// loop. Computed afterwards it would be `accounts − Σ(full allocations)`,
  /// because a fresh cycle promises its whole budget before the next salary has
  /// arrived - deeply negative, and nothing to do with what the user has spare.
  ///
  /// ### Three refusals
  ///
  /// **Null banks nothing.** With no account on file the pool is *unknown*, not
  /// zero, and it is never coalesced. The leftovers are swept alone.
  ///
  /// **Negative banks nothing.** A negative pool means the envelopes already
  /// promise more than exists; moving money back out of savings to settle that
  /// is a second behaviour nobody asked for. It mirrors the leftover loop,
  /// which banks positive leftovers only.
  ///
  /// **A non-EGP period banks nothing.** [deriveUnallocatedMoney] answers in
  /// EGP by construction. `Money`'s operators throw across currencies, and a
  /// throw in here would abort a rollover halfway through, leaving some
  /// envelopes carried and some not. The pool term is skipped for such a
  /// period; its leftovers, already in its own currency, are swept as usual.
  ///
  /// ### Catch-up needs no flag
  ///
  /// The pool is recomputed at every boundary and still lands once. After the
  /// first close it is sitting in the savings envelope, whose balance is part
  /// of `envelopes`, so the next boundary computes `−Σ(spending allocations)` -
  /// negative, and the negative rule keeps it out. "Once per catch-up" falls
  /// out of the arithmetic rather than being tracked.
  ///
  /// ## The nomination follows its envelope
  ///
  /// Returns the id the nominated savings envelope now has, or null if no
  /// target was resolved, and persists it to
  /// [UserPreferences.sweepTargetEnvelopeId] on the way out.
  ///
  /// Envelopes are period-scoped, so [_clone] gives the carried envelope a new
  /// [EnvelopeId]; [_resolveSweepTarget] matches on the stored id; and nothing
  /// used to update that id. The sweep therefore worked at the first boundary
  /// after the user nominated a target and was silently dead from the second
  /// on - not only for the pool but for the per-envelope leftovers that were
  /// here before it. Nobody would see it: a close with no target skips quietly,
  /// which is the correct behaviour when the user really has not chosen one.
  ///
  /// Only a *resolved* target is written. A null target is left exactly as
  /// stored - not cleared, not replaced with a guess - because null already
  /// means "the user has not chosen, so skip", and a close that could not find
  /// the envelope this time is not evidence about what they want.
  Future<String?> _closeCycle({
    required BudgetPeriod from,
    required BudgetPeriod to,
    required String? sweepTargetId,
  }) async {
    final envelopes = await _envelopeRepository.getByBudgetPeriod(from.id);
    if (envelopes.isEmpty) return null;

    final currency = envelopes.first.allocatedAmount.currency;
    var sweptMinor = 0;

    for (final envelope in envelopes) {
      if (envelope.isSavings) continue;
      final leftover = envelope.availableAmount;
      if (leftover.isPositive) sweptMinor += leftover.minorUnits;
    }

    if (currency == Currency.egp) {
      final pool = deriveUnallocatedMoney(
        activeAccounts: await _accountRepository.getActive(),
        // The same list the loop above swept, archived envelopes included -
        // see the doc comment.
        periodEnvelopes: envelopes,
      );
      if (pool != null && pool.isPositive) sweptMinor += pool.minorUnits;
    }

    final swept = Money.fromMinor(sweptMinor, currency);
    final target = _resolveSweepTarget(envelopes, sweepTargetId);

    String? movedTargetId;
    for (final envelope in envelopes) {
      final isTarget = target != null && envelope.id == target.id;
      final carriedBalance = envelope.isSavings
          ? envelope.savedAmount
          : Money.zero(currency);

      final created = await _envelopeRepository.create(
        _clone(
          envelope,
          periodId: to.id,
          // Spending: nothing carried, the leftover has gone to savings.
          // Savings: the whole balance, plus anything swept in if this is the
          // nominated target.
          rollover: isTarget ? carriedBalance + swept : carriedBalance,
        ),
      );
      // The id the repository stored, not the one handed to it, so that an
      // implementation which assigns its own key cannot leave the preference
      // pointing at a row that does not exist.
      if (isTarget) movedTargetId = created.id.value;
    }

    if (movedTargetId != null) await _repointSweepTarget(movedTargetId);
    return movedTargetId;
  }

  /// Carries envelopes into [to] unchanged, balances and spending included.
  ///
  /// Used when the cycle day changed rather than the cycle ending: the same
  /// month's money, described by different boundaries.
  ///
  /// Nothing is swept - the month has not finished - but the clones still get
  /// new ids, so the nomination has to be carried across here too. Otherwise
  /// changing the cycle day, which is a setting the user is invited to change,
  /// would silently kill every sweep from that day on.
  ///
  /// Matched on the stored id alone, with none of [_resolveSweepTarget]'s
  /// checks. This is not a sweep deciding where to put money; it is a pointer
  /// being kept aimed at the row it was already aimed at. Whether that row is a
  /// suitable target is still decided at the next close, exactly as before.
  Future<void> _moveEnvelopes({
    required BudgetPeriod from,
    required BudgetPeriod to,
    required String? sweepTargetId,
  }) async {
    final envelopes = await _envelopeRepository.getByBudgetPeriod(from.id);
    String? movedTargetId;
    for (final envelope in envelopes) {
      final created = await _envelopeRepository.create(
        _clone(
          envelope,
          periodId: to.id,
          rollover: envelope.rolloverAmount,
          spent: envelope.spentAmount,
        ),
      );
      if (sweepTargetId != null && envelope.id.value == sweepTargetId) {
        movedTargetId = created.id.value;
      }
    }

    if (movedTargetId != null) await _repointSweepTarget(movedTargetId);
  }

  /// Stores [newId] as the nominated sweep target.
  ///
  /// Re-reads before writing. [UserPreferencesRepository.update] writes the
  /// whole row from an entity, and the snapshot [ensureCurrentPeriod] took at
  /// the top is many repository round-trips old by the time a close finishes -
  /// long enough for a settings screen to have changed something else. Reading
  /// again narrows the window to this one call; there is no single-column
  /// write on the interface to close it entirely.
  ///
  /// A no-op when the id is already stored, so the ordinary case of a period
  /// that has nothing to move does not churn `updated_at`.
  Future<void> _repointSweepTarget(String newId) async {
    final current = await _preferencesRepository.get();
    if (current.sweepTargetEnvelopeId == newId) return;
    await _preferencesRepository.update(
      current.copyWith(sweepTargetEnvelopeId: newId),
    );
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
