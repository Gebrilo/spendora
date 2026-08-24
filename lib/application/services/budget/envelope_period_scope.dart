/// The one place "does this transaction belong to that envelope's period?" is
/// answered.
///
/// Envelopes are period-scoped rows: each carries a [BudgetPeriodId], and
/// `BudgetCycleService` clones them under **new ids** at every cycle boundary.
/// "Groceries" in July and "Groceries" in August are two rows that share
/// nothing but a name. An envelope therefore describes one month's money, and a
/// transaction only spends it if the transaction happened in that month.
///
/// ## What went wrong without this
///
/// `EnvelopeSpendSync` summed `getByEnvelope`, which is *every* transaction ever
/// assigned to the envelope, and nothing compared the row's date against the
/// period the envelope belongs to. Meanwhile the assignment side handed out
/// *today's* envelopes whatever the row was dated: ingestion categorised against
/// `ensureCurrentPeriod()`, and both the review inbox and the manual form
/// offered `currentEnvelopesProvider`.
///
/// On default settings that is not a corner case. The first background sweep
/// after install reads ninety days of SMS (`scanLookbackDays`, up to 730), so a
/// quarter of a year of old purchases landed in *this month's* envelopes. The
/// symptom hid: Insights is date-filtered and Home's transaction list is
/// period-filtered, so the inflating row was invisible on both while fully
/// present in the envelope's **Spent**. Rollover then compounded it rather than
/// correcting it - `BudgetCycleService._closeCycle` banks `availableAmount`,
/// computed from the inflated spend, so a wrong figure was swept into savings as
/// real money.
///
/// ## Enforced from both ends, deliberately
///
/// [countsInEnvelopePeriod] is applied at *summation* and the assignment paths
/// are corrected separately, and neither half makes the other redundant:
///
/// * The summation half is what **repairs data already written wrongly**. Every
///   bad assignment made before this existed simply stops counting; no migration
///   walks the table and no row has to be rewritten.
/// * The assignment half is what stops a *new* row being filed somewhere it will
///   never count from, which would be a silent no-op the user could not explain.
///
/// ## The boundary rule
///
/// A row dated **exactly on** `startDate` counts, and so does one dated exactly
/// on `endDate`. That is [BudgetPeriod.containsDate], reused rather than
/// reimplemented: it truncates to the calendar day first, so a purchase at 23:59
/// on the last day of the cycle is inside it rather than lost between one period
/// ending at midnight and the next beginning. It agrees with
/// `BudgetPeriodRepositoryImpl.getByDate`, whose SQL is `start_date <= d AND
/// end_date >= d` over the same truncated day, so "which period does this date
/// fall in" and "does this date fall in that period" cannot answer differently.
/// It also matches the convention `opening_balance_window.dart` sets for the
/// other date boundary in the budget: exactly-on is in.
///
/// Periods tile the calendar without gaps or overlaps, so inclusive-at-both-ends
/// cannot double-count: `endDate` is computed as the day *before* the next
/// period starts.
library;

import '../../../domain/entities/budget_period.dart';
import '../../../domain/entities/envelope.dart';
import '../../../domain/entities/transaction.dart';
import '../../../domain/value_objects/entity_id.dart';

/// Whether [tx] happened during [period].
///
/// A null [period] answers true, and for the same reason a null account does in
/// [countsAfterOpeningBalance]: it is the "the envelope names a period this
/// caller could not resolve" case - a period row deleted out from under it, or a
/// list loaded before the period was written. There is no window to judge the
/// row against, and dropping it would remove real spending from a total on the
/// strength of a failed lookup. Understating an envelope's spend on a dangling
/// reference is the louder failure: the envelope would report money still
/// available that has already gone.
bool countsInEnvelopePeriod(BudgetPeriod? period, Transaction tx) {
  if (period == null) return true;
  return period.containsDate(tx.transactionDate);
}

/// [transactions], less the rows dated outside [period].
///
/// The period is one value for the whole list, unlike the per-row account in
/// [afterOpeningBalances]: every row here was assigned to a single envelope, and
/// an envelope belongs to exactly one period.
List<Transaction> withinEnvelopePeriod(
  List<Transaction> transactions,
  BudgetPeriod? period,
) {
  if (period == null) return transactions;
  return transactions
      .where((tx) => countsInEnvelopePeriod(period, tx))
      .toList();
}

/// [periods] keyed by id, for resolving an envelope's `budgetPeriodId`.
///
/// Build it once per sync. `EnvelopeSpendSync.sync` runs after **every**
/// transaction the user enters, and a lookup per envelope - let alone per row -
/// would put an N+1 query on that path; see `_PeriodIndex` there.
Map<BudgetPeriodId, BudgetPeriod> indexPeriodsById(
  Iterable<BudgetPeriod> periods,
) {
  return {for (final period in periods) period.id: period};
}

/// The envelope in [candidates] that is [source] carried into another period,
/// or null when that period has no counterpart.
///
/// ## Why this is matched on the name
///
/// It should not have to be. An envelope carries `id`, `name`, `icon`, `kind`
/// and `budgetPeriodId` and **nothing that survives a cycle** - there is no
/// series or template id linking "Groceries in June" to "Groceries in July",
/// even though `BudgetCycleService._clone` creates the second from the first and
/// knows perfectly well that it did. So the name, narrowed by [Envelope.kind],
/// is the only handle there is.
///
/// It is a weak one, and the weakness is worth stating plainly rather than
/// hiding behind a fuzzy match:
///
/// * Rename "Groceries" to "Food" and every earlier period's counterpart stops
///   matching. A merchant rule learned before the rename falls through to the
///   heuristics, and an old row offered a picker sees the period's own list -
///   both correct-ish outcomes, neither one the user asked for.
/// * Two envelopes of the same name and kind in one period would be
///   indistinguishable. Nothing forbids that today; the first is taken.
///
/// The alternative - matching on the stored id - is not "fragile in a different
/// way", it is simply wrong: the id belongs to one period by construction, so
/// following it is how a merchant rule learned in June came to file an August
/// purchase against June's envelope, rewriting a **closed** period's
/// `spent_amount_minor` whose leftover `_closeCycle` had already swept into
/// savings.
///
/// The real fix is a stable per-series id on the envelope row, which is a
/// migration. Until then, matching by name is chosen because its failure mode is
/// "did not categorise", and the id's failure mode is "moved money in a month
/// the user has closed".
///
/// [kind] is part of the match because a savings envelope and a spending
/// envelope run in opposite directions - see `Envelope`'s two-kinds table - and
/// filing a purchase into the wrong one inverts the arithmetic rather than
/// merely misplacing it.
Envelope? matchEnvelopeInPeriod(
  Envelope source,
  Iterable<Envelope> candidates,
) {
  final name = source.name.trim().toLowerCase();
  for (final candidate in candidates) {
    if (candidate.kind != source.kind) continue;
    if (candidate.name.trim().toLowerCase() == name) return candidate;
  }
  return null;
}
