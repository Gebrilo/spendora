import '../../../domain/entities/envelope.dart';
import '../../../domain/enums/transaction_status.dart';
import '../../../domain/enums/transaction_type.dart';
import '../../../domain/repositories/envelope_repository.dart';
import '../../../domain/repositories/transaction_repository.dart';
import '../../../domain/value_objects/entity_id.dart';
import '../../../domain/value_objects/money.dart';
import '../notifications/budget_alert_evaluator.dart';

/// Keeps `envelopes.spent_amount_minor` in step with the transactions
/// assigned to each envelope, and raises a budget alert when a spend change
/// crosses a threshold.
///
/// The spent figure is *recomputed* from the transaction rows rather than
/// incremented, so it stays correct when a transaction is edited,
/// re-categorized, ignored, or deleted. Any code path that changes which
/// transactions belong to an envelope should call [sync] afterwards.
///
/// Because every spend change - manual entry and SMS ingestion alike - funnels
/// through [sync], this is also the one place where "did that purchase push the
/// envelope over its threshold?" can be answered exactly once per crossing.
/// [sync] therefore runs the read-decide-write step documented in
/// `budget_alert_evaluator.dart` right after storing the new spend.
///
/// Savings envelopes take part in the spend recomputation - money can be put
/// into one and taken back out - but never in the alerts: see
/// `budget_alert_evaluator.dart`. Income assigned to a savings envelope counts
/// as a contribution rather than being ignored, which is what makes it the
/// "credit" envelope it is meant to be.
///
/// The alert is handed out through the injected [onAlert] callback rather than a
/// notification service, so this class keeps no dependency on the notification
/// subsystem: the decision of *what* a notification says (and whether the body
/// may name amounts and merchants at all - see the `genericNotifications`
/// privacy preference) belongs to the caller that wires the callback up.
class EnvelopeSpendSync {
  /// Warning threshold used when no [warnPercentReader] is supplied.
  ///
  /// Mirrors `UserPreferences.envelopeWarnPercent`'s own default so a caller
  /// that omits the reader behaves like a user who never changed the setting.
  static const int defaultWarnPercent = 80;

  final EnvelopeRepository _envelopeRepository;
  final TransactionRepository _transactionRepository;

  /// Called when a spend change crosses an alert threshold. Optional so tests
  /// and callers that do not want alerts can omit it.
  ///
  /// Omitting it is also how "the user turned envelope threshold alerts off"
  /// is modelled: the level bookkeeping in [sync] still runs, so re-enabling
  /// the preference does not replay a crossing the user has already passed.
  ///
  /// The envelope passed in has already had the new spend stored, so its
  /// `usedPercentage` is the figure the alert was raised on.
  ///
  /// Exceptions thrown here are swallowed. Delivering a notification is a side
  /// effect of saving a transaction, never a reason to fail one, and the level
  /// is recorded regardless (see [sync]).
  final Future<void> Function(Envelope envelope, BudgetAlertLevel level)?
      onAlert;

  /// Supplies the user's configured warning percentage.
  ///
  /// A function rather than a `UserPreferencesRepository` so this service does
  /// not depend on the preferences layer: the caller decides where the number
  /// comes from and how aggressively it is cached (this is read once per
  /// [sync], so a provider wiring a raw SQLite read in adds a round-trip per
  /// envelope). Asynchronous because the real source is a database row.
  ///
  /// The value is passed through unvalidated - `normalizeWarnPercent` inside
  /// the evaluator is the single place untrusted thresholds are clamped. When
  /// this is null, or when reading it fails, [defaultWarnPercent] is used;
  /// losing the setting must not switch budget alerts off.
  final Future<int> Function()? warnPercentReader;

  EnvelopeSpendSync({
    required EnvelopeRepository envelopeRepository,
    required TransactionRepository transactionRepository,
    this.onAlert,
    this.warnPercentReader,
  })  : _envelopeRepository = envelopeRepository,
        _transactionRepository = transactionRepository;

  /// Recomputes and stores the spent amount for a single envelope, then
  /// evaluates the result against the budget alert thresholds.
  Future<void> sync(EnvelopeId envelopeId) async {
    final envelope = await _envelopeRepository.getById(envelopeId);
    if (envelope == null) return;

    final transactions = await _transactionRepository.getByEnvelope(envelopeId);

    var spentMinor = 0;
    for (final tx in transactions) {
      if (tx.status == TransactionStatus.ignored) continue;

      // A charge in another currency is not spend against this envelope's
      // budget, and its minor units are not this envelope's minor units. There
      // is no exchange rate in this app - see `totalAccountBalanceProvider` -
      // so the choice is to exclude it or to count USD 60.00 as E£ 60.00, which
      // is what the bare `minorUnits` sum below used to do.
      if (tx.amount.currency != envelope.currency) continue;

      if (tx.transactionType.affectsEnvelopeSpending) {
        spentMinor += tx.amount.minorUnits.abs();
      } else if (tx.transactionType == TransactionType.refund) {
        // A refund against an envelope gives budget back.
        spentMinor -= tx.amount.minorUnits.abs();
      } else if (envelope.isSavings && tx.transactionType.isIncome) {
        // A deposit into a savings envelope is the whole point of one: it is
        // money in, so it counts as negative spend and raises `savedAmount`
        // (= allocated + rollover - spent). Only for savings envelopes -
        // income landing in a *spending* envelope is not a contribution to
        // its budget and has never counted towards one.
        //
        // Ordered after the refund branch, which is also an inflow type and
        // is already handled for both kinds.
        spentMinor -= tx.amount.minorUnits.abs();
      }
    }

    await _envelopeRepository.updateSpentAmount(
      envelopeId,
      Money.fromMinor(spentMinor, envelope.currency),
    );

    await _syncAlertLevel(envelopeId);
  }

  /// Recomputes the spent amount for several envelopes.
  Future<void> syncAll(Iterable<EnvelopeId> envelopeIds) async {
    for (final id in envelopeIds) {
      await sync(id);
    }
  }

  /// Runs the read-decide-write step from `budget_alert_evaluator.dart`.
  ///
  /// Called only after [sync] has stored the new spend, because the whole
  /// point is to evaluate the *post-transaction* usage figure.
  Future<void> _syncAlertLevel(EnvelopeId envelopeId) async {
    // Re-read rather than reuse the envelope [sync] already fetched: that copy
    // still carries the pre-transaction spend, and evaluating it would miss
    // the crossing or announce it a purchase late while every test still
    // passed. The read also doubles as the "deleted mid-sync" check below.
    final updated = await _envelopeRepository.getById(envelopeId);
    if (updated == null) return;

    final usedPercentage = updated.usedPercentage;
    // One threshold for both calls below. Passing different values to
    // evaluateBudgetAlert and resetLevelFor would clear the stored level while
    // usage was still inside the warning band, warning again on every later
    // purchase.
    final warnPercent = await _readWarnPercent();
    final lastAnnouncedLevel =
        await _envelopeRepository.getAlertLevel(envelopeId);

    // The kind is what keeps a savings envelope out of the spending alerts
    // entirely: `evaluateBudgetAlert` returns null for one before it looks at
    // the percentage at all, so no amount of saving can announce an
    // overspend. See the note at the top of `budget_alert_evaluator.dart`.
    final alert = evaluateBudgetAlert(
      usedPercentage: usedPercentage,
      lastAnnouncedLevel: lastAnnouncedLevel,
      warnPercent: warnPercent,
      kind: updated.kind,
    );

    if (alert != null) {
      await _deliver(updated, alert);
      // Recorded even when delivery failed or no callback was wired up:
      // an alert left unrecorded is retried on every later transaction.
      // Never `warnPercent` - the column holds the 0/80/100 tier marker.
      await _envelopeRepository.setAlertLevel(envelopeId, alert.storedLevel);
      return;
    }

    // Only reachable when the evaluator was silent; the two are complements
    // covering this one usage figure between them, not alternatives.
    final reset = resetLevelFor(
      usedPercentage: usedPercentage,
      warnPercent: warnPercent,
    );
    // `reset != lastAnnouncedLevel` skips rewriting 0 over 0, which is the
    // common case for every under-threshold envelope on every sync. It cannot
    // skip a real clear: `resetLevelFor` only ever returns 0, so the write is
    // dropped exactly when the column already holds that.
    if (reset != null && reset != lastAnnouncedLevel) {
      await _envelopeRepository.setAlertLevel(envelopeId, reset);
    }
  }

  Future<int> _readWarnPercent() async {
    final reader = warnPercentReader;
    if (reader == null) return defaultWarnPercent;
    try {
      return await reader();
    } catch (_) {
      // A preferences read that fails must not abort the sync - the spend is
      // already stored - nor silence alerts. Fall back to the default.
      return defaultWarnPercent;
    }
  }

  Future<void> _deliver(Envelope envelope, BudgetAlertLevel level) async {
    final callback = onAlert;
    if (callback == null) return;
    try {
      await callback(envelope, level);
    } catch (_) {
      // Deliberately swallowed: see [onAlert]. The caller owns delivery and
      // its own error reporting; a failed notification must neither fail the
      // transaction that triggered it nor stop the level being recorded.
    }
  }
}
