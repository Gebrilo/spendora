/// Wiring between the notification-agnostic services and the delivery layer.
///
/// Everything under `lib/application/services/notifications` is deliberately
/// policy-free: `NotificationService` delivers what it is handed,
/// `EnvelopeSpendSync` and `MessageIngestionService` hand out *events* through
/// injected callbacks, and `SummaryScheduler` takes the preferences it should
/// obey as an argument. This file is the layer that closes the loop, so it is
/// where all of the policy actually lives:
///
/// * which of the four per-category preferences gates which alert;
/// * what the body says, and whether it may name an amount, an envelope or a
///   merchant at all (`UserPreferences.genericNotifications`);
/// * where the notification ids and the deep links come from;
/// * when `init()` runs, and when the OS-side summary alarms are re-registered.
///
/// ## `init()` is awaited on the delivery path, not hoped for
///
/// `LocalNotificationService` fails *silently* in both directions when `init()`
/// has not completed: `tz.local` is still `Etc/UTC`, so a schedule lands two or
/// three hours early in Egypt, and the Android channel does not exist, so a
/// post is discarded with no exception and nothing the app can observe. Rather
/// than rely on a startup hook having run first, every delivery in this file
/// goes through [readyNotificationServiceProvider], whose future *is* the
/// `init()` call. Riverpod caches it, and `init()` itself is idempotent and safe
/// against overlapping callers, so the cost is one await on the very first alert
/// and nothing after that. A screen that reaches for the service before startup
/// has finished therefore waits for init instead of racing it.
///
/// The one thing the startup hook adds is [notificationStartupProvider], which
/// re-registers the summary alarms on every launch — see its own notes for why
/// that has to happen every time.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/entities/envelope.dart';
import '../../domain/entities/parsed_transaction.dart';
import '../../domain/entities/user_preferences.dart';
import '../services/notifications/app_notification.dart';
import '../services/notifications/budget_alert_evaluator.dart';
import '../services/notifications/local_notification_service.dart';
import '../services/notifications/notification_deep_links.dart';
import '../services/notifications/notification_service.dart';
import '../services/notifications/summary_scheduler.dart';
import 'preferences_providers.dart';

/// The delivery boundary, **not yet initialized**.
///
/// Overridden with `FakeNotificationService` in tests. Production code should
/// reach for [readyNotificationServiceProvider] instead: calling `show` or
/// `scheduleWeekly` on this instance before `init()` has completed is the
/// silent-failure case `LocalNotificationService` asserts on in debug builds.
/// Deep links from tapped notifications, held until something can route them.
///
/// A queue of one rather than a stream, and the distinction is what makes cold
/// start work. Tapping a notification while the app is dead launches it, and
/// the tap is reported during `init()` — before `SpendoraApp` has built a
/// router to receive it. A stream would deliver that to nobody. Holding the
/// value means the listener picks it up whenever it does appear, in either
/// order.
///
/// Only the newest link is kept. Two taps before the router exists is one user
/// changing their mind, not a queue to replay, and the second is the answer.
class NotificationDeepLinkQueue extends StateNotifier<String?> {
  /// Creates an empty queue.
  NotificationDeepLinkQueue() : super(null);

  /// Records a tapped notification's payload, if it names a route this app
  /// emits.
  ///
  /// Validated here rather than at the point of navigation so an unroutable
  /// payload never becomes pending state at all: see
  /// [resolveNotificationDeepLink] for why one can arrive.
  void push(String? payload) {
    final String? target = resolveNotificationDeepLink(payload);
    if (target == null) return;
    state = target;
  }

  /// Returns the pending link and clears it, so a rebuild does not navigate a
  /// second time.
  String? take() {
    final String? pending = state;
    state = null;
    return pending;
  }
}

/// The pending deep link from a tapped notification, or null.
final notificationDeepLinkProvider =
    StateNotifierProvider<NotificationDeepLinkQueue, String?>(
  (ref) => NotificationDeepLinkQueue(),
);

final notificationServiceProvider = Provider<NotificationService>((ref) {
  // The service is handed a sink, not the router. Routing needs `GoRouter`,
  // which lives in `lib/presentation`; this layer records *that* a link was
  // tapped and leaves acting on it to whoever is watching
  // [notificationDeepLinkProvider]. That also keeps the callback safe in the
  // WorkManager isolate, where there is no router and nothing is listening:
  // pushing there sets a value in a container that is about to be torn down,
  // which costs nothing and crashes nothing.
  return LocalNotificationService(
    onDeepLink: ref.read(notificationDeepLinkProvider.notifier).push,
  );
});

/// The delivery boundary with `init()` already awaited.
///
/// This is the provider every call site should use. The future is the `init()`
/// call, so awaiting it is what makes "the channels exist and `tz.local` is
/// real" true rather than assumed. Cached by Riverpod, and `init()` returns
/// immediately once it has succeeded, so repeat reads cost nothing.
final readyNotificationServiceProvider =
    FutureProvider<NotificationService>((ref) async {
  final NotificationService service = ref.watch(notificationServiceProvider);
  await service.init();
  return service;
});

/// Registers the weekly and month-start summaries with the OS.
///
/// Built on the raw service on purpose, so a test can override
/// [notificationServiceProvider] and read the recorded schedules back. Its
/// methods assert that `init()` has run, so every caller here goes through
/// [readyNotificationServiceProvider] first.
final summarySchedulerProvider = Provider<SummaryScheduler>((ref) {
  return SummaryScheduler(ref.watch(notificationServiceProvider));
});

/// Starts the notification subsystem and keeps the summary alarms alive.
///
/// Activated once per app start (`SpendoraApp.initState` reads it) and never
/// awaited by anything on screen. It does two things:
///
/// 1. subscribes to [userPreferencesProvider] so any later write re-registers
///    the summaries;
/// 2. re-registers the summaries once, now, from the current preferences.
///
/// `init()` is *not* one of them. It is awaited inside each queued reschedule
/// instead - see the comment on `enqueue` for why doing it once up front made a
/// single transient failure permanent for the session.
///
/// ## Why step 2 has to happen on *every* launch
///
/// Not belt and braces. The two summary alarms live in the OS, and Android
/// loses them for reasons the app never hears about: a force-stop clears them,
/// clear-from-recents clears them on several OEM skins, an app update clears
/// them, and `inexactAllowWhileIdle` alarms do not survive a reboot. Nothing
/// re-creates them on its own. Re-registering on each launch is the only thing
/// that keeps a weekly summary arriving in week six.
///
/// ## Why step 1 exists as well
///
/// Turning `notifySummary` off has to reach the OS, or two alarms the user has
/// just opted out of keep firing for days. `SummaryScheduler.reschedule`
/// cancels both ids on every call and in both directions, which makes it
/// idempotent, so the listener does not need to diff `notifySummary` — firing
/// on any preference write is both correct and cheaper than tracking which
/// field changed.
///
/// The same listener is what covers the end of onboarding:
/// `PreferencesActions.completeOnboarding` invalidates
/// [userPreferencesProvider], so finishing the first-run flow re-registers the
/// summaries at the first moment the preferences are real.
///
/// ## The failure mode this exists to prevent
///
/// If `reschedule` is never called the result is total silence with nothing
/// logged anywhere: the `notifySummary` toggle writes a row no scheduler ever
/// reads, and the user simply never hears from Spendora again. There is no
/// exception to catch, which is why `notification_wiring_test.dart` asserts the
/// call happens at startup and again after a preference write.
final notificationStartupProvider = FutureProvider<void>((ref) async {
  final SummaryScheduler scheduler = ref.watch(summarySchedulerProvider);

  // Reschedules are serialized through this chain rather than fired in
  // parallel. Each one cancels both ids and then re-registers them, so two
  // overlapping runs could interleave a cancel between the other's cancel and
  // its schedule, leaving the OS holding one alarm instead of two.
  Future<void> pending = Future<void>.value();

  void enqueue(UserPreferences preferences) {
    pending = pending.then((_) async {
      // `init()` is awaited **inside** the queued work rather than once before
      // the listener is registered, and that placement is the whole point.
      //
      // This provider is a plain `FutureProvider` that nothing invalidates, so
      // it runs exactly once per app start. Bailing out early on a failed init
      // therefore did not skip one reschedule, it skipped every reschedule for
      // the rest of the session - including the one that carries
      // `notifySummary: false` to the OS. Alarms registered on a previous
      // launch would go on firing for days after the user switched them off,
      // which is the exact failure the class doc says this listener exists to
      // prevent. One transient throw out of `tz_data.initializeTimeZones()` was
      // enough to cause it.
      //
      // `_initializedService` invalidates the init on failure, so attempting it
      // here means every later preference write is also a retry. Once it
      // succeeds the provider is cached and this costs nothing.
      final NotificationService? service = await _initializedService(ref);
      if (service == null) {
        // Scheduling anyway would trip the service's own assert in debug and,
        // with `tz.local` still UTC, register alarms hours off in release.
        debugPrint(
          'Spendora: notifications unavailable, summaries left unregistered',
        );
        return;
      }
      await scheduler.reschedule(preferences);
    }).catchError((Object error, StackTrace stackTrace) {
      debugPrint('Spendora: could not reschedule summaries: $error');
      debugPrintStack(stackTrace: stackTrace);
    });
  }

  // One mechanism covers both the launch registration and every later write:
  // `fireImmediately` makes the current value a "change" too. Registering an
  // initial `reschedule` separately from this listener double-registers on
  // every launch, because reading the preferences is itself the transition from
  // `AsyncLoading` to `AsyncData` that the listener reports.
  ref.listen<AsyncValue<UserPreferences>>(
    userPreferencesProvider,
    (AsyncValue<UserPreferences>? previous, AsyncValue<UserPreferences> next) {
      // Settled data only, and the `isLoading` half of that test is the
      // load-bearing one. An invalidated `FutureProvider` that already had a
      // value republishes it as an `AsyncData` with `isLoading` *true* -- the
      // refreshing state -- carrying the **stale** preferences, and only then
      // publishes the new value. A `next is AsyncData` check therefore passes
      // twice per write and reschedules the first time from the row the user
      // just replaced.
      if (next.isLoading || next.hasError) return;
      final UserPreferences? settled = next.valueOrNull;
      if (settled == null) return;
      enqueue(settled);
    },
    fireImmediately: true,
  );

  try {
    // Folded into this future so that awaiting startup means "the summaries are
    // registered", which is what the test asserts on.
    await ref.read(userPreferencesProvider.future);
    await pending;
  } catch (error, stackTrace) {
    // A preferences read that fails leaves the summaries unregistered, which is
    // silent by nature -- so it is said out loud here rather than left sitting
    // in an `AsyncError` nobody reads. `main()` already refuses to start the
    // app on a database this broken.
    debugPrint('Spendora: could not schedule summaries: $error');
    debugPrintStack(stackTrace: stackTrace);
  }
});

/// Turns the services' notification-agnostic callbacks into delivered alerts.
///
/// Reached through [notificationDispatcherProvider] and wired into
/// `envelopeSpendSyncProvider` and `messageIngestionServiceProvider`. Every
/// method here is a callback body those services invoke, which is why each one
/// re-reads the preferences instead of closing over a snapshot: a toggle flipped
/// in Settings has to take effect on the next transaction, not on the next app
/// start.
class NotificationDispatcher {
  /// Creates a dispatcher that reads through [_ref].
  const NotificationDispatcher(this._ref);

  final Ref _ref;

  /// `EnvelopeSpendSync.warnPercentReader`.
  ///
  /// The service invokes this **once per envelope**, so a `syncAll` over a
  /// twelve-envelope budget asks twelve times, and its dartdoc makes caching
  /// the caller's job. The cache is [userPreferencesProvider] itself: a
  /// `FutureProvider` holds its resolved value until something invalidates it,
  /// and every setter in `PreferencesActions` does exactly that, so those twelve
  /// reads collapse into one SQLite round-trip that still reflects a change made
  /// a second ago.
  ///
  /// The raw `envelopeWarnPercent` is passed through **unclamped**. The
  /// evaluator's `normalizeWarnPercent` is the single place a threshold is
  /// bounded, and it clamps to 1-99 — wider than the 50-95 the settings UI
  /// writes — precisely so a legacy row of 20 keeps warning at 20 instead of
  /// being silently moved. Pre-clamping here to the UI's range would undo that.
  Future<int> envelopeWarnPercent() async =>
      (await _preferences()).envelopeWarnPercent;

  /// `EnvelopeSpendSync.onAlert`.
  ///
  /// The preference is read *here*, inside the callback, rather than deciding
  /// whether to pass a callback at all when the provider is built. Two reasons,
  /// and the first is the important one:
  ///
  /// * `notifyEnvelopeThreshold` must gate the notification and nothing else.
  ///   The service records the crossing whether or not this callback speaks, so
  ///   a user who turns alerts off, walks past 80% and turns them back on is not
  ///   shouted at about a crossing they have already seen. Gating the service's
  ///   own bookkeeping — by passing `onAlert: null` — would replay it.
  /// * A toggle flipped in Settings applies to the very next transaction.
  Future<void> envelopeThresholdCrossed(
    Envelope envelope,
    BudgetAlertLevel level,
  ) async {
    final UserPreferences preferences = await _preferences();
    if (!preferences.notifyEnvelopeThreshold) return;

    await _show(
      envelopeAlertNotification(
        envelope: envelope,
        level: level,
        generic: preferences.genericNotifications,
      ),
    );
  }

  /// `MessageIngestionService.onSalaryDetected`.
  ///
  /// Fires once per ingested salary message — the pipeline only reaches this
  /// past its duplicate check — and is gated by `notifySalary`, read at the
  /// moment of delivery for the same reason as above.
  Future<void> salaryDetected(ParsedTransaction parsed) async {
    final UserPreferences preferences = await _preferences();
    if (!preferences.notifySalary) return;

    await _show(
      salaryNotification(
        parsed: parsed,
        generic: preferences.genericNotifications,
      ),
    );
  }

  Future<UserPreferences> _preferences() =>
      _ref.read(userPreferencesProvider.future);

  Future<void> _show(AppNotification notification) async {
    final NotificationService? service = await _initializedService(_ref);
    await service?.show(notification);
  }
}

/// Provider for the notification dispatcher.
final notificationDispatcherProvider = Provider<NotificationDispatcher>(
  NotificationDispatcher.new,
);

/// Awaits `init()` and hands back the service, or null if init failed.
///
/// A failed `init()` is reported and then *forgotten*: `FutureProvider` caches
/// an error as firmly as a value, so without the invalidate one transient
/// failure — a clock that threw while the time-zone database was resolving —
/// would leave every later alert reading that same cached exception, and
/// notifications would be permanently dead for the rest of the session.
/// `LocalNotificationService.init` is deliberately retryable; this keeps that
/// true one layer up.
Future<NotificationService?> _initializedService(Ref ref) async {
  try {
    return await ref.read(readyNotificationServiceProvider.future);
  } catch (error, stackTrace) {
    debugPrint('Spendora: notification init failed: $error');
    debugPrintStack(stackTrace: stackTrace);
    ref.invalidate(readyNotificationServiceProvider);
    return null;
  }
}

// ---------------------------------------------------------------------------
// Deep links
// ---------------------------------------------------------------------------
//
// Spelled out rather than imported from `AppRoutes`. This layer is reachable
// from a background isolate (Task 13) and must stay clear of
// `lib/presentation`, which pulls in Flutter widgets and the router;
// `scan_job.dart` sets the same precedent with `reviewInboxDeepLink`.

/// Route an envelope alert opens, matching `AppRoutes.envelopeDetail`.
String envelopeDeepLink(String envelopeId) => '/envelopes/$envelopeId';

/// Route the salary alert opens, matching `AppRoutes.envelopes`.
///
/// The envelope list rather than the transaction: the point of the alert is
/// "your salary landed, now allocate it", and allocation happens here.
const String envelopesDeepLink = '/envelopes';

// ---------------------------------------------------------------------------
// Copy
// ---------------------------------------------------------------------------
//
// Public so a test can assert on a composed alert directly, and pure so those
// assertions need no container. What `generic` changes is the *body* only; see
// the note on the titles below.

/// The alert for an envelope that has crossed a budget threshold.
///
/// The id comes from [notificationIdForEnvelope], so each envelope owns a
/// notification slot: with one shared id a warning about Groceries would
/// silently replace the warning about Fuel, and cancelling one would cancel the
/// other.
///
/// ## What `generic` redacts
///
/// [UserPreferences.genericNotifications] means "this may be read off my lock
/// screen by whoever is holding my phone". So the generic body names no envelope
/// and no figure — not the amount, not the budget, and not the percentage
/// either, since "Groceries at 96%" is exactly the sort of thing the flag exists
/// to keep off a lock screen. It still says enough to be worth tapping, and the
/// deep link still opens the right envelope once the phone is unlocked.
///
/// The titles are the same in both branches, and free of names and figures in
/// both, for the reason `scan_job.dart` gives: a title shows on a lock screen
/// just as a body does, so there is nothing to gain from putting something there
/// that the generic branch would strip out of the body.
AppNotification envelopeAlertNotification({
  required Envelope envelope,
  required BudgetAlertLevel level,
  required bool generic,
}) {
  final bool overspent = level == BudgetAlertLevel.overspent;

  return AppNotification(
    id: notificationIdForEnvelope(envelope.id.value),
    channel: NotificationChannelId.budgetAlerts,
    title: overspent ? 'Envelope overspent' : 'Envelope nearing its budget',
    body: generic
        ? (overspent
            ? 'One of your envelopes has gone over budget. Tap to see which.'
            : 'One of your envelopes is nearing its budget. Tap to see which.')
        : (overspent
            ? '${envelope.name} is over budget: '
                '${envelope.spentAmount.format()} spent of '
                '${envelope.totalBudget.format()}.'
            : '${envelope.name} is at '
                '${envelope.usedPercentage.round()}% of its budget: '
                '${envelope.spentAmount.format()} spent of '
                '${envelope.totalBudget.format()}.'),
    deepLink: envelopeDeepLink(envelope.id.value),
  );
}

/// The alert for a detected salary credit.
///
/// Uses the reserved [salaryDetectedNotificationId] rather than an id derived
/// from the transaction: a second detection *should* replace an un-actioned
/// first one, because the call to action ("fund your envelopes") is the same
/// either way and two banners would only bury it.
///
/// The generic body drops the amount and keeps the call to action, which is the
/// whole value of the alert. The title says "salary" in both branches: the
/// privacy flag is about amounts and merchant names, and a bank sending a salary
/// SMS in the first place is not something the app is hiding.
AppNotification salaryNotification({
  required ParsedTransaction parsed,
  required bool generic,
}) {
  return AppNotification(
    id: salaryDetectedNotificationId,
    channel: NotificationChannelId.income,
    title: 'Salary received',
    body: generic
        ? 'Your salary has landed. Tap to fund your envelopes.'
        : '${parsed.amount.format()} has landed. Tap to fund your envelopes.',
    deepLink: envelopesDeepLink,
  );
}
