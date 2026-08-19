/// Pure decision logic for envelope budget alerts.
///
/// Deliberately free of Flutter, Riverpod, repository and plugin dependencies
/// so every branch — including hostile input — can be exercised in unit tests.
library;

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
/// * `usedPercentage <= 0` — nothing spent, or refunds outweigh spending.
///   Never an alert, whatever the threshold says.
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
}) {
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
/// A non-finite [usedPercentage] returns null: stored state is never discarded
/// on the strength of a broken number.
int? resetLevelFor({
  required double usedPercentage,
  required int warnPercent,
}) {
  if (!usedPercentage.isFinite) return null;
  return usedPercentage < normalizeWarnPercent(warnPercent) ? 0 : null;
}
