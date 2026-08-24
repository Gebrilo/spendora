/// Registration and isolate body of the hourly background SMS sweep.
///
/// `scan_job.dart` owns the *decision* — "did the sweep find anything worth
/// saying, and what should it say" — as a plain function over injected
/// collaborators. This file owns everything that decision cannot be tested
/// with: handing the work to WorkManager, and rebuilding the world inside the
/// background isolate before calling it.
///
/// ## Android only
///
/// Registered from `main()` behind `Platform.isAndroid`. iOS has no SMS access
/// at all, so there is nothing for a sweep to read, and `BGAppRefreshTask`
/// would not run reliably enough to be worth the code either way.
///
/// ## Nothing is inherited by the isolate
///
/// WorkManager runs [callbackDispatcher] in a *fresh* isolate with a fresh
/// Dart heap. Every piece of state the app set up at launch is absent, and each
/// absence fails silently rather than loudly:
///
/// 1. **Plugins are not registered.** [DartPluginRegistrant.ensureInitialized]
///    runs first, before anything else, because the entire path is
///    plugin-backed — `flutter_secure_storage` for the database key,
///    `path_provider` for its location, `sqflite_sqlcipher` to open it,
///    `flutter_local_notifications` to deliver. Without it
///    `SmsInboxReader.readMessages` catches `MissingPluginException` and
///    returns `[]`, so the sweep reports a clean run over an empty inbox with
///    no exception to find.
/// 2. **No Riverpod container crosses the boundary.** The isolate builds its
///    own (see [_runSweepFromContainer]) and disposes it before returning.
/// 3. **`LocalNotificationService.init()` has not run here.** It is awaited
///    below through `readyNotificationServiceProvider`. It sets `tz.local` and
///    creates the four Android channels, and Android *discards* a notification
///    posted to a channel that does not exist — in release, with the debug
///    assert compiled out, that is silent. Channel creation is idempotent, so
///    running it every sweep is free.
/// 4. **`DatabaseProvider`'s connection cache is `static`, and statics are
///    per-isolate**, so the sweep asks SQLCipher to open `spendora.db` for
///    itself. What it actually gets back, whenever the app's process is still
///    alive, is the connection the UI isolate is already using — which is why
///    the sweep must never close it. [_runSweepFromContainer] has the full
///    account, and it is the single most surprising thing on this path.
///
/// ## Failure is quiet by design, so the sweep logs
///
/// `readMessages` swallows `MissingPluginException`, `processBatch` collects
/// per-message errors instead of throwing, the two notification callbacks
/// swallow whatever they throw, and `runScanJob` swallows `SmsReadException`.
/// A misconfigured isolate is therefore indistinguishable from an empty inbox.
/// Every branch here prints a line prefixed `Spendora bg-scan:` so
/// `adb logcat | grep -i spendora` can tell the two apart, and the
/// `SmsScanResult` counters — including `failed` and `errors` — are printed on
/// every sweep.
library;

import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:workmanager/workmanager.dart';

import '../../../data/datasources/database_provider.dart';
import '../../../domain/entities/envelope.dart';
import '../../../domain/entities/user_preferences.dart';
import '../../../domain/repositories/transaction_repository.dart';
import '../../providers/budget_providers.dart';
import '../../providers/message_ingestion_providers.dart';
import '../../providers/notification_providers.dart';
import '../../providers/preferences_providers.dart';
import '../../providers/repository_providers.dart';
import '../budget/envelope_spend_sync.dart';
import '../message_ingestion/message_ingestion_service.dart';
import '../message_ingestion/message_source.dart';
import '../message_ingestion/sms_inbox_reader.dart';
import '../notifications/app_notification.dart';
import '../notifications/budget_alert_evaluator.dart';
import '../notifications/notification_service.dart';
import 'foreground_marker.dart';
import 'scan_job.dart';

/// Unique name of the periodic work request.
///
/// WorkManager keys the schedule on this string and persists it, so it must
/// never change: a renamed task leaves the old schedule running forever with
/// nothing able to cancel it.
const String scanTaskUniqueName = 'com.spendora.hourly-sms-scan';

/// Task name handed to [Workmanager.registerPeriodicTask] and matched inside
/// [callbackDispatcher].
const String scanTaskName = 'sms-scan';

/// How often the sweep runs.
///
/// An hour is the shortest interval worth having: WorkManager's floor is 15
/// minutes, but each sweep re-reads the user's whole chosen window
/// (`UserPreferences.scanLookbackDays`, reaching the sweep through
/// [SmsScanConfig.fromPreferences]) and every message in it goes through a
/// hash lookup, so a quarter-hourly sweep would spend four times the battery
/// to find the same nothing. That cost is now the user's to set, and it scales
/// with the window: a two-year window is the same sweep over eight times the
/// messages. A bank SMS that arrives while the app is closed is worth hearing
/// about within the hour, not within the quarter hour.
const Duration scanFrequency = Duration(hours: 1);

/// Delay before the first sweep of a freshly registered schedule.
///
/// The first sweep is the expensive one — the whole window the user chose, and
/// nothing in it deduplicated yet: three months and up to 720 messages on the
/// default setting, two years and up to 5,840 at the maximum. It would
/// otherwise start seconds after launch, while the user is still in
/// onboarding. The foreground marker would skip it anyway; this just avoids
/// burning the slot.
const Duration scanInitialDelay = Duration(minutes: 15);

/// Above this many newly ingested transactions, a sweep counts as a backfill
/// and its envelope threshold alerts are suppressed. See
/// [isBackfillSweep].
const int backfillProcessedLimit = 3;

// ---------------------------------------------------------------------------
// Registration
// ---------------------------------------------------------------------------

/// Registers the hourly sweep with the OS. Call once from `main()`.
///
/// A no-op off Android. Never throws: a device that refuses the registration
/// (WorkManager disabled by an OEM battery manager, for one) must still get an
/// app.
Future<void> registerBackgroundScan() async {
  if (!Platform.isAndroid) return;

  try {
    await Workmanager().initialize(callbackDispatcher);
    await Workmanager().registerPeriodicTask(
      scanTaskUniqueName,
      scanTaskName,
      frequency: scanFrequency,
      initialDelay: scanInitialDelay,
      // `update`, so relaunching the app neither stacks a second schedule nor
      // resets the period of the running one. `keep` would also avoid
      // duplicates but would pin the *first* frequency this install ever
      // registered for the lifetime of the install, so changing
      // [scanFrequency] in a later release would silently have no effect on
      // existing users. Needs WorkManager 2.8+; the plugin ships 2.11.
      existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
    );
    _log('registered $scanTaskUniqueName every ${scanFrequency.inMinutes}min');
  } catch (error, stackTrace) {
    _log('could not register the background sweep: $error');
    debugPrintStack(stackTrace: stackTrace);
  }
}

/// WorkManager's entry point into the background isolate.
///
/// Must be a top-level function annotated `@pragma('vm:entry-point')`: the
/// annotation is what keeps it in the AOT snapshot, and its address is what
/// Android persists at registration time and looks up an hour later.
@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((String taskName, Map<String, dynamic>? _) async {
    // Anything else is a task this build no longer knows about — a leftover
    // schedule from an older version, say. Report success so WorkManager stops
    // retrying it rather than backing off forever.
    if (taskName != scanTaskName) {
      _log('ignoring unknown background task "$taskName"');
      return true;
    }
    return runBackgroundScan();
  });
}

// ---------------------------------------------------------------------------
// The isolate body
// ---------------------------------------------------------------------------

/// Runs one sweep in the background isolate.
///
/// Returns true when the sweep is finished with — including when it decided
/// not to run at all — and false only when retrying might help, since a false
/// return is what makes WorkManager back off and try again.
Future<bool> runBackgroundScan() async {
  // First, before anything: every step below reaches a plugin.
  DartPluginRegistrant.ensureInitialized();

  // Printed before any decision is taken, so that "the isolate never started"
  // and "the isolate started and found nothing" are distinguishable in logcat.
  _log('sweep starting');

  // Belt and braces — registration is already gated on Android — but a sweep
  // is meaningless without an SMS inbox to read.
  if (!Platform.isAndroid) return true;

  // Checked before the database is opened, because not opening a second
  // connection is the entire point of the check.
  if (await ForegroundMarker().isRecent()) {
    _log('skipped: the app was in the foreground in the last '
        '${foregroundRecencyWindow.inSeconds}s');
    return true;
  }

  await _logSmsChannelReachability();

  final ProviderContainer container = ProviderContainer();
  try {
    return await _runSweepFromContainer(container);
  } on DatabaseKeyUnavailableException catch (error) {
    // The database is on disk but its key could not be read from the Keystore.
    // In the UI this is fatal and gets a screen of its own; here it is worth a
    // retry, because the most likely cause in the background is a device that
    // has not been unlocked since boot, which fixes itself.
    _log('database key unavailable, will retry: $error');
    return false;
  } catch (error, stackTrace) {
    _log('sweep failed: $error');
    debugPrintStack(stackTrace: stackTrace);
    return false;
  } finally {
    // A fresh container per sweep is legitimate precisely because it is
    // disposed here: it exists to build one object graph over one database
    // connection for one sweep, and nothing outside this isolate can observe
    // it. Reusing the app's providers is not an option — no container crosses
    // an isolate boundary.
    container.dispose();

    // The database connection is deliberately **not** closed here. See the
    // note on [_runSweepFromContainer] — the connection is shared with the UI
    // isolate, and closing it takes the app's database away from underneath
    // the user.
  }
}

/// Builds the object graph and runs the sweep over it.
///
/// Split from [runBackgroundScan] so the construction reads as one list. The
/// repositories come from the container, but [EnvelopeSpendSync] and the
/// ingestion service are built by hand rather than read from their providers,
/// for two reasons the sweep depends on: `onAlert` has to reach
/// [EnvelopeAlertQueue] instead of going straight out as a notification, and
/// the `SmsScanResult` has to be observable (see [ObservedIngestionService]).
///
/// ## The database connection here is the UI's own, and must not be closed
///
/// `DatabaseProvider`'s cache is per-isolate, so this isolate calls
/// `openDatabase` for itself — but WorkManager's engine runs inside the *app's
/// process*, and sqflite keeps `_singleInstancesByPath` and its database map in
/// **static** fields of the Android plugin. Statics are per-process, not
/// per-engine, so the second open for `spendora.db` does not open anything: it
/// returns the id of the connection the UI isolate is already using, flagged
/// `recovered`.
///
/// Two consequences, and the first was learnt the hard way on device:
///
/// 1. **Never close the database from the sweep.** `close` removes the entry
///    from that static map and closes the underlying `SQLiteDatabase`, while
///    the UI isolate's Dart side still holds the id and believes it is open.
///    The next thing the user touches throws
///    `DatabaseException(database_closed 1)` — observed here by toggling a
///    setting after a sweep, before the close was removed. The connection is
///    left to the process, which is also where it came from; a later sweep
///    recovers the same one rather than accumulating another.
/// 2. **"Database is locked" cannot arise between these two isolates**, because
///    there are not two connections to contend. The WAL and `busy_timeout`
///    pragmas in `DatabaseProvider._onOpen` are insurance against that dedup
///    ceasing to apply — a second process, an `android:process` on the worker,
///    `singleInstance: false` — and cost one pragma each per open.
///
/// One hazard the dedup does create, debug builds only: sqflite's
/// `rollbackActiveTransactionOnOpen` defaults to `kDebugMode`, so a sweep that
/// opens while the UI isolate is *inside* a transaction issues a forced
/// `ROLLBACK` on the shared connection and silently abandons the UI's
/// transaction. In release the flag is false and the open is inert.
Future<bool> _runSweepFromContainer(ProviderContainer container) async {
  final UserPreferences preferences =
      await container.read(userPreferencesProvider.future);
  final TransactionRepository transactions =
      container.read(transactionRepositoryProvider);
  final NotificationDispatcher dispatcher =
      container.read(notificationDispatcherProvider);

  final EnvelopeAlertQueue alerts = EnvelopeAlertQueue();

  final EnvelopeSpendSync spendSync = EnvelopeSpendSync(
    envelopeRepository: container.read(envelopeRepositoryProvider),
    transactionRepository: transactions,
    // The sweep is exactly the path this matters on: it reads months of SMS,
    // and rows predating an account's opening balance are already inside it.
    accountRepository: container.read(accountRepositoryProvider),
    // And exactly the path the period filter matters on too: a first sweep
    // reads ninety days of SMS by default, every day of which predates the
    // period the envelopes it is syncing belong to.
    periodRepository: container.read(budgetPeriodRepositoryProvider),
    // Buffered rather than delivered: whether a crossing found while catching
    // up on three months of history deserves a notification cannot be decided
    // until the sweep is over and its size is known. The *level* is still
    // written by EnvelopeSpendSync either way, so a suppressed crossing is not
    // replayed by the next sweep.
    onAlert: alerts.add,
    warnPercentReader: dispatcher.envelopeWarnPercent,
  );

  final ObservedIngestionService ingestion = ObservedIngestionService(
    parserRegistry: container.read(messageParserRegistryProvider),
    categorizationEngine: container.read(categorizationEngineProvider),
    transactionRepository: transactions,
    accountRepository: container.read(accountRepositoryProvider),
    budgetPeriodRepository: container.read(budgetPeriodRepositoryProvider),
    envelopeSpendSync: spendSync,
    // The background sweep can be the first thing to run after a cycle day
    // passes, so it has to be able to advance the budget itself.
    budgetCycle: container.read(budgetCycleServiceProvider),
    // Delivered as it happens. A salary SMS is rare, the alert is the app's
    // core habit loop, and the id is fixed so a second detection replaces the
    // first rather than stacking on it.
    onSalaryDetected: dispatcher.salaryDetected,
  );

  // Awaited here rather than left to the first `show`, so that a failure to
  // initialise is reported once, in one place, instead of being swallowed
  // per-alert. A null service means the sweep still runs and still ingests —
  // the transactions land in the review queue either way — and only the
  // announcements are lost.
  NotificationService? notifications;
  try {
    notifications = await container.read(
      readyNotificationServiceProvider.future,
    );
  } catch (error) {
    _log('notification init failed; sweeping without announcements: $error');
  }
  final NotificationService? ready = notifications;

  return runBackgroundSweep(
    reader: container.read(smsInboxReaderProvider),
    ingestion: ingestion,
    scanResult: () => ingestion.lastScanResult,
    alerts: alerts,
    preferences: preferences,
    readBacklogCount: transactions.getNeedsReviewCount,
    show: (AppNotification notification) async =>
        ready?.show(notification),
    deliverEnvelopeAlert: dispatcher.envelopeThresholdCrossed,
  );
}

/// The sweep itself, over injected collaborators.
///
/// Everything platform-shaped has been resolved by the caller, so this is
/// unit-testable with mocks: the ordering below (backlog first, sweep, log,
/// then the two notification decisions) and the backfill rule are the parts
/// worth asserting on.
@visibleForTesting
Future<bool> runBackgroundSweep({
  required SmsInboxReader reader,
  required MessageIngestionService ingestion,
  required SmsScanResult? Function() scanResult,
  required EnvelopeAlertQueue alerts,
  required UserPreferences preferences,
  required Future<int> Function() readBacklogCount,
  required Future<void> Function(AppNotification notification) show,
  required Future<void> Function(Envelope envelope, BudgetAlertLevel level)
      deliverEnvelopeAlert,
}) async {
  // Read before the sweep on purpose. `runScanJob` needs the *total* backlog
  // for its body while triggering on the per-sweep delta, and it clamps the
  // total up to the delta, so a figure read a few seconds early can never
  // produce "5 new, 2 waiting in total".
  final int backlog = await readBacklogCount();

  final AppNotification? review = await runScanJob(
    reader: reader,
    ingestion: ingestion,
    config: SmsScanConfig.fromPreferences(preferences),
    notifyNeedsReview: preferences.notifyNeedsReview,
    genericContent: preferences.genericNotifications,
    backlogCount: backlog,
  );

  final SmsScanResult? result = scanResult();
  _logScanResult(result);

  if (isBackfillSweep(result)) {
    // The aggregate review alert below still tells the user that something
    // happened, which is the honest summary of a backfill.
    final int dropped = alerts.discard();
    if (dropped > 0) {
      _log('suppressed $dropped envelope threshold alert(s): backfill sweep '
          'ingested ${result?.processed} transactions');
    }
  } else {
    final int delivered = await alerts.flush(deliverEnvelopeAlert);
    if (delivered > 0) _log('delivered $delivered envelope threshold alert(s)');
  }

  // Last, so it is the alert sitting on top of the shade: it is the one with
  // something for the user to do.
  if (review != null) {
    _log('announcing review alert: ${review.body}');
    await show(review);
  }

  return true;
}

/// Whether [result] describes a sweep that was catching up rather than keeping
/// up.
///
/// ## The rule, and why this one
///
/// More than [backfillProcessedLimit] newly ingested transactions in a single
/// sweep means backfill, and backfill suppresses envelope threshold alerts.
///
/// The number that matters is `processed` — transactions actually created —
/// and not the number of messages read. Every sweep re-reads the same window —
/// whatever the user set, 90 days by default, via
/// [SmsScanConfig.fromPreferences] — and discards almost all of it at the
/// duplicate check, so "how many messages did we look at" is large and, for
/// any one user, roughly constant — and larger still for a wide window. A
/// rule built on it would suppress envelope alerts forever, and would suppress
/// them harder the more history the user asked for. `processed` is the delta:
/// on a settled install an hour of spending is nought to two transactions, so
/// three is a generous ceiling for "keeping up".
///
/// What it buys: the first sweep after install ingests the whole chosen window
/// of history — three months by default, up to two years if the user asks for
/// it — and six envelopes crossing 80% and then 100% along the way is up to
/// twelve notifications posted at once, from a background isolate, about
/// spending the user did weeks ago and cannot act on. None of that is news.
/// The same is true of the smaller catch-up after a phone has been off for a
/// day.
///
/// What it costs: a genuine burst — four bank SMS inside one hour, the last of
/// which pushes Groceries over budget — is not announced until the *next*
/// transaction in that envelope. That is the right trade at this threshold: a
/// four-transaction hour is rare, the review alert still fires, and the
/// envelope screen shows the crossing the moment the user opens the app.
///
/// The alternative rule — suppress when the triggering message is more than a
/// few hours old — is not available here: `EnvelopeSpendSync.onAlert` is handed
/// an envelope and a level, with no reference to the message or the transaction
/// that caused it, so the callback cannot see the age of anything.
///
/// A null [result] means the scan never ran (SMS unavailable, permission
/// revoked, the read threw), in which case nothing was ingested and the queue
/// is empty regardless.
bool isBackfillSweep(SmsScanResult? result) =>
    result != null && result.processed > backfillProcessedLimit;

// ---------------------------------------------------------------------------
// Collaborators the sweep needs and the app does not
// ---------------------------------------------------------------------------

/// A [MessageIngestionService] that remembers its last [SmsScanResult].
///
/// `runScanJob` returns an [AppNotification] and nothing else — by design, so
/// that its own decision stays testable — but the sweep needs the counters
/// behind it for two things it cannot do without: the backfill rule in
/// [isBackfillSweep] reads `processed`, and `failed`/`errors` are the only
/// evidence that would ever explain a field failure. A subclass that observes
/// one method in passing keeps both without touching the reviewed pipeline.
class ObservedIngestionService extends MessageIngestionService {
  /// Creates an observing ingestion service. Arguments are the pipeline's own.
  ObservedIngestionService({
    required super.parserRegistry,
    required super.categorizationEngine,
    required super.transactionRepository,
    required super.accountRepository,
    required super.budgetPeriodRepository,
    required super.envelopeSpendSync,
    super.budgetCycle,
    super.onSalaryDetected,
  });

  /// Result of the most recent [scanSmsInbox], or null if it never ran.
  SmsScanResult? get lastScanResult => _lastScanResult;
  SmsScanResult? _lastScanResult;

  @override
  Future<SmsScanResult> scanSmsInbox(
    SmsInboxReader reader, {
    SmsScanConfig config = const SmsScanConfig(),
    void Function(int processed, int total)? onProgress,
  }) async {
    final SmsScanResult result = await super.scanSmsInbox(
      reader,
      config: config,
      onProgress: onProgress,
    );
    _lastScanResult = result;
    return result;
  }
}

/// Holds the envelope threshold crossings a sweep raised, pending the decision
/// on whether to announce them.
///
/// The crossings arrive one at a time, from inside the sweep, and the rule that
/// judges them ([isBackfillSweep]) needs a figure that only exists once the
/// sweep has finished — so they wait here in the meantime.
///
/// This queue governs *notifications only*. `EnvelopeSpendSync` writes
/// `envelopes.last_alert_level` whether or not the callback speaks, exactly as
/// it does for a user who has switched threshold alerts off, so a crossing
/// dropped by [discard] is not raised again by the next sweep.
class EnvelopeAlertQueue {
  final List<_PendingEnvelopeAlert> _pending = <_PendingEnvelopeAlert>[];

  /// How many crossings are waiting.
  int get length => _pending.length;

  /// `EnvelopeSpendSync.onAlert`: records a crossing without announcing it.
  Future<void> add(Envelope envelope, BudgetAlertLevel level) async {
    _pending.add(_PendingEnvelopeAlert(envelope, level));
  }

  /// Hands every recorded crossing to [deliver], in the order they were raised,
  /// and empties the queue. Returns how many were delivered.
  ///
  /// Order matters when one envelope crosses 80% and then 100% inside a single
  /// sweep: both alerts carry the same `notificationIdForEnvelope`, so the
  /// second replaces the first, and the user should be left looking at
  /// "overspent" rather than "nearing its budget".
  Future<int> flush(
    Future<void> Function(Envelope envelope, BudgetAlertLevel level) deliver,
  ) async {
    final List<_PendingEnvelopeAlert> pending =
        List<_PendingEnvelopeAlert>.of(_pending);
    _pending.clear();

    for (final _PendingEnvelopeAlert alert in pending) {
      // Matches how `EnvelopeSpendSync` treats its own callback: one alert
      // that failed to deliver must not cost the rest of them.
      try {
        await deliver(alert.envelope, alert.level);
      } catch (error) {
        _log('envelope alert for ${alert.envelope.id.value} failed: $error');
      }
    }
    return pending.length;
  }

  /// Empties the queue without announcing anything. Returns how many were
  /// dropped.
  int discard() {
    final int dropped = _pending.length;
    _pending.clear();
    return dropped;
  }
}

class _PendingEnvelopeAlert {
  const _PendingEnvelopeAlert(this.envelope, this.level);

  final Envelope envelope;
  final BudgetAlertLevel level;
}

// ---------------------------------------------------------------------------
// Logging
// ---------------------------------------------------------------------------

/// Prints one line of sweep diagnostics.
///
/// `debugPrint` rather than a logging package, and left in release builds on
/// purpose: this is the only window into a run that has no UI, and everything
/// on this path fails silently. The prefix is what makes
/// `adb logcat | grep -i spendora` a usable tool. Nothing here may name an
/// amount or a merchant — logcat is readable by `adb` on any developer machine.
void _log(String message) => debugPrint('Spendora bg-scan: $message');

/// Logs the counters `runScanJob` discards.
///
/// `failed` and `errors` are the point. `processBatch` collects per-message
/// exceptions into `errors` rather than throwing, so without this line a sweep
/// in which every single message failed to parse looks exactly like a sweep of
/// an empty inbox. The errors are parser and repository messages, not message
/// bodies.
void _logScanResult(SmsScanResult? result) {
  if (result == null) {
    _log('no scan ran: SMS is unavailable, or the permission is not granted');
    return;
  }

  _log('scan done in ${result.duration.inMilliseconds}ms: $result');
  if (result.failed > 0) {
    _log('${result.failed} message(s) failed: ${result.errors.join(' | ')}');
  }
}

/// Reports whether the SMS platform channel answers *in this isolate*.
///
/// Purely diagnostic, and worth the ten lines because of how the alternative
/// presents: `SmsPermissionService.checkPermission` maps
/// `MissingPluginException` to `SmsPermissionStatus.unknown`, `isEnabled` then
/// reads that as "not granted", and `runScanJob` returns null — so an
/// unreachable channel and a user who never granted READ_SMS produce byte-for-
/// byte identical behaviour and no log line between them.
///
/// The channel name is duplicated from `sms_permission_service.dart` rather
/// than imported, because the point is to talk to the channel directly instead
/// of through the layer that hides the exception.
Future<void> _logSmsChannelReachability() async {
  const MethodChannel channel = MethodChannel('com.spendora/sms');
  try {
    final String? status = await channel.invokeMethod<String>(
      'checkPermission',
    );
    _log('sms channel answered, permission=$status');
  } on MissingPluginException catch (error) {
    _log('SMS CHANNEL UNREACHABLE in the background isolate ($error). '
        'The handler lives in the `spendora_sms` plugin package precisely so '
        'that GeneratedPluginRegistrant puts it on every engine, this one '
        'included — it used to be registered in '
        'MainActivity.configureFlutterEngine, which runs for the activity '
        'engine alone, and the sweep read an empty inbox for as long as that '
        'was true. Seeing this line again means the registration itself broke: '
        'check that the path dependency on packages/spendora_sms is still in '
        'pubspec.yaml and that SpendoraSmsPlugin appears in '
        'GeneratedPluginRegistrant.java.');
  } catch (error) {
    _log('sms channel failed: $error');
  }
}
