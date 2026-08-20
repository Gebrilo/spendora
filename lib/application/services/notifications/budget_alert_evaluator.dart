/// Pure decision logic for envelope budget alerts.
///
/// Deliberately free of Flutter, Riverpod, repository and plugin dependencies
/// so every branch — including hostile input — can be exercised in unit tests.
///
/// ## Calling sequence
///
/// The two functions here are one read-decide-write step, and callers (see
/// `EnvelopeSpendSync`) must run them in this order:
///
/// ```
/// await envelopeRepo.updateSpentAmount(id, newSpend);      // 1. store the spend
/// final used = (await envelopeRepo.getById(id))!.usedPercentage;  // 2. re-read after 1
/// final alert = evaluateBudgetAlert(
///   usedPercentage: used,
///   lastAnnouncedLevel: await envelopeRepo.getAlertLevel(id),
///   warnPercent: prefs.envelopeWarnPercent,
/// );
/// if (alert != null) {                                     // 3. announce, then record
///   await notify(alert);
///   await envelopeRepo.setAlertLevel(id, alert.storedLevel);
/// } else {                                                 // 4. only when 3 was silent
///   final reset = resetLevelFor(
///     usedPercentage: used,
///     warnPercent: prefs.envelopeWarnPercent,
///   );
///   if (reset != null) await envelopeRepo.setAlertLevel(id, reset);
/// }
/// ```
///
/// Four things make or break it:
///
/// 1. **Re-read `usedPercentage` after the new spend is stored.** Evaluating
///    the pre-transaction figure misses the crossing or reports it a purchase
///    late, and every test in the suite still passes while it does so.
/// 2. **[resetLevelFor] runs only when [evaluateBudgetAlert] returned null.**
///    They are complements covering one usage figure between them, not
///    alternatives to choose from.
/// 3. **Pass the same `warnPercent` to both.** A mismatch clears the stored
///    level while usage is still inside the warning band, so the next
///    transaction warns all over again — a notification per purchase.
/// 4. **Persist [BudgetAlertLevel.storedLevel]**, never `warnPercent`, and
///    persist it even if delivering the notification failed; otherwise the
///    same alert is retried on every later transaction.
///
/// The `de-duplication contract` group in
/// `test/unit/application/budget_alert_evaluator_test.dart` drives that exact
/// sequence over a run of transactions and asserts each crossing is announced
/// once.
///
/// ## Savings envelopes are not evaluated at all
///
/// Both alerts here describe money *leaving* an envelope, and both read worse
/// the further along you are. An `EnvelopeKind.savings` envelope runs the
/// other way: money goes in and 100% of the goal is the thing the user was
/// aiming at. Announcing "Envelope overspent" because someone finished saving
/// for their holiday would be the single worst thing this module could do, so
/// [evaluateBudgetAlert] refuses to grade a savings envelope at all and
/// returns null for one whatever its usage figure says.
///
/// The guard lives here rather than in the caller on purpose: this is the one
/// function every alert in the app is decided by, so a future caller cannot
/// reintroduce the bug by forgetting to check the kind first.
library;

import '../../../domain/enums/envelope_kind.dart';

/// How far past its budget an envelope has gone.
enum BudgetAlertLevel {
  /// Reached the warning threshold but still within budget.
  nearingBudget(80),

  /// Spent its whole budget or more.
  overspent(100);

  const BudgetAlertLevel(this.storedLevel);

  /// Value persisted in `envelopes.last_alert_level`.
  ///
  /// These are fixed severity markers, *not* the configured warning
  /// percentage: a warning raised with `warnPercent: 55` still stores 80.
  /// The only values this file ever asks a caller to store are 0 (nothing
  /// announced) and these two.
  final int storedLevel;
}

/// Lowest warning threshold the evaluator will act on.
///
/// A threshold of 0 (or below) would make `usedPercentage >= warnPercent` true
/// for a completely untouched envelope, alerting on every envelope in the app.
/// Such a value is out of range rather than meaningful, so it is pulled up to
/// this bound instead.
const int minWarnPercent = 1;

/// Highest warning threshold the evaluator will act on.
///
/// Keeps the near-budget band (`[warnPercent, 100)`) strictly below the
/// overspent band (`[100, infinity)`) so the two levels can never collide.
const int maxWarnPercent = 99;

/// Brings an untrusted warning percentage into `[minWarnPercent,
/// maxWarnPercent]`.
///
/// `warnPercent` reaches this file from `UserPreferences.envelopeWarnPercent`,
/// which is read straight out of SQLite. A legacy row, a hand-edited database
/// or a directly constructed entity can carry 0, 100, a negative or 250, and
/// the repository's `?? 80` fallback only covers a NULL column. Clamping here
/// means the evaluator is correct on its own, without relying on any caller
/// having sanitised the value first.
///
/// Out-of-range values are clamped rather than replaced by the 80 default, and
/// rather than rejected: a corrupt row degrades to a still-useful threshold
/// instead of silently switching budget alerts off. Silence is the one failure
/// mode a budget alert cannot afford.
///
/// These bounds are deliberately wider than
/// `UserPreferences.minEnvelopeWarnPercent` / `maxEnvelopeWarnPercent` (50–95),
/// which is the range the settings UI writes, and they should **not** be
/// consolidated onto those constants. `UserPreferencesRepositoryImpl._fromRow`
/// does not clamp on read and `UserPreferences.normalized()` only applies on
/// write, so a legacy row of, say, 20 arrives here untouched. Narrowing to 50
/// would move when those users get warned; clamping to [minWarnPercent] keeps
/// their threshold while still ruling out the values that break the logic.
int normalizeWarnPercent(int warnPercent) {
  if (warnPercent < minWarnPercent) return minWarnPercent;
  if (warnPercent > maxWarnPercent) return maxWarnPercent;
  return warnPercent;
}

/// Decides whether an envelope's spending warrants an alert.
///
/// Returns null when nothing should be announced — either usage is below the
/// threshold, or this level was already announced. Announcing on every spend
/// above the threshold would mean a notification per transaction.
///
/// Bands, after [normalizeWarnPercent] is applied to [warnPercent]:
///
/// * `usedPercentage <= 0` — nothing spent, or refunds outweigh spending:
///   never an alert. This guard is belt and braces, not load-bearing. Because
///   [minWarnPercent] is 1, a non-positive percentage already falls short of
///   every clamped threshold, so deleting the line would not change a single
///   result. It stays as an explicit statement that an untouched envelope is
///   never an alert, so that lowering [minWarnPercent] later cannot quietly
///   make one.
/// * `[warnPercent, 100)` — [BudgetAlertLevel.nearingBudget].
/// * `[100, infinity)` — [BudgetAlertLevel.overspent].
///
/// The overspent band is tested first, so **overspent always wins at 100%**.
/// A stored `warnPercent` of 100 or more therefore cannot swallow the
/// overspent alert; it is clamped to [maxWarnPercent], giving a heads-up at
/// 99% followed by the overspend announcement at 100%.
///
/// [lastAnnouncedLevel] is the value previously stored by
/// `EnvelopeRepository.setAlertLevel` and is compared by severity, so an
/// unexpected value behaves like the nearest known level below it: a negative
/// counts as "nothing announced", and anything at or above 100 suppresses
/// both alerts until [resetLevelFor] clears it (which happens as soon as usage
/// drops back under the threshold, and in any case at the next budget period,
/// since the level is stored per envelope and envelopes are per period).
///
/// [kind] decides whether the envelope is graded on spending at all.
/// `EnvelopeKind.savings` returns null immediately — see the note at the top
/// of this file. It defaults to `EnvelopeKind.spending` so the many existing
/// call sites and tests that predate savings envelopes keep their meaning; the
/// default is the safe one, because a spending envelope evaluated as such is
/// exactly what used to happen.
///
/// A non-finite [usedPercentage] returns null: NaN or an infinity means the
/// percentage calculation is broken, not that the user overspent, and a
/// broken number must not raise a user-visible alert. `Envelope
/// .usedPercentage` returns 0 early when the total budget is zero, so today
/// the division cannot produce one — this guard exists so a later change to
/// that calculation fails quietly instead of firing bogus notifications.
BudgetAlertLevel? evaluateBudgetAlert({
  required double usedPercentage,
  required int lastAnnouncedLevel,
  required int warnPercent,
  EnvelopeKind kind = EnvelopeKind.spending,
}) {
  // Checked before anything else, so no later branch can reach an alert for a
  // savings envelope however its percentage was computed.
  if (!kind.usesSpendingAlerts) return null;
  if (!usedPercentage.isFinite) return null;
  if (usedPercentage <= 0) return null;

  if (usedPercentage >= BudgetAlertLevel.overspent.storedLevel) {
    return lastAnnouncedLevel >= BudgetAlertLevel.overspent.storedLevel
        ? null
        : BudgetAlertLevel.overspent;
  }

  if (usedPercentage >= normalizeWarnPercent(warnPercent)) {
    return lastAnnouncedLevel >= BudgetAlertLevel.nearingBudget.storedLevel
        ? null
        : BudgetAlertLevel.nearingBudget;
  }

  return null;
}

/// The level to store when usage has fallen back below the threshold, or null
/// to leave the stored level alone.
///
/// Clearing it lets a refund followed by fresh spending warn again.
///
/// This is the exact complement of [evaluateBudgetAlert]: both apply
/// [normalizeWarnPercent] to [warnPercent], so whenever this returns 0 the
/// evaluator is guaranteed to be silent at that same usage. A threshold
/// mismatch between the two would clear the stored level while usage was still
/// inside the warning band, and the next transaction would warn all over
/// again — the notification-per-purchase bug this module exists to prevent.
///
/// Negative and non-finite percentages are handled differently on purpose, and
/// it is not an oversight that only one of them clears the level. A negative
/// percentage is a real figure — refunds outweighed spending — so it is
/// genuinely under the threshold and clears the level like any other
/// under-threshold value. NaN or an infinity says nothing about usage at all,
/// so it returns null: stored state is never discarded on the strength of a
/// broken number.
int? resetLevelFor({
  required double usedPercentage,
  required int warnPercent,
}) {
  if (!usedPercentage.isFinite) return null;
  return usedPercentage < normalizeWarnPercent(warnPercent) ? 0 : null;
}
