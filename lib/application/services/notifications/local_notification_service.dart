/// `flutter_local_notifications` implementation of [NotificationService].
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
// The full database, not `latest_10y.dart`. The 10-year variant is 66 KB
// against 253 KB, but it carries only five years of *future* transitions, and
// these alarms are meant to keep repeating on an install nobody updates.
// Losing a transition years from now would shift the weekly summary by an hour
// with nothing on the device to explain why.
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import 'app_notification.dart';
import 'notification_service.dart';

/// Android launcher icon used as the notification's small icon.
///
/// Must exist as a drawable/mipmap resource or Android drops the notification
/// silently, which is why it is named once here rather than per call site.
const String _androidNotificationIcon = '@mipmap/ic_launcher';

/// Delivers alerts through `flutter_local_notifications`.
///
/// Holds no policy: see [NotificationService] for why the preference checks and
/// the `genericNotifications` privacy decision stay with the caller.
///
/// ## Android only
///
/// Plugin initialization and channel creation only run on Android. Spendora's
/// alerting is driven by bank SMS parsing, which exists nowhere else, and
/// calling `initialize()` on a platform whose settings were not supplied throws
/// an `ArgumentError` inside the plugin. Everything degrades to a no-op instead.
///
/// ## Isolate-scoped state
///
/// [init] configures process-wide state — the plugin's method channel and the
/// `timezone` package's location database — that a background isolate does not
/// inherit. A WorkManager task must construct its own instance and await [init]
/// before showing anything.
///
/// Skipping it fails silently in both directions, which is why the delivery
/// methods assert on it: Android *discards* a notification posted to a channel
/// that was never created, with no exception and nothing the app can observe,
/// and an uninitialised `tz.local` is `Etc/UTC`, which puts every schedule two
/// or three hours early in Egypt.
class LocalNotificationService implements NotificationService {
  /// Creates the service.
  ///
  /// [plugin] and [now] exist for tests and for the background isolate, which
  /// wants its own plugin instance rather than the app's.
  ///
  /// [onDeepLink] receives [AppNotification.deepLink] when the user taps an
  /// alert. Left null the payload is simply discarded; routing is deliberately
  /// somebody else's problem.
  LocalNotificationService({
    FlutterLocalNotificationsPlugin? plugin,
    DateTime Function()? now,
    this.onDeepLink,
  }) : _plugin = plugin ?? FlutterLocalNotificationsPlugin(),
       _now = now ?? DateTime.now;

  final FlutterLocalNotificationsPlugin _plugin;
  final DateTime Function() _now;

  /// Called with the tapped alert's deep link, if one was set.
  final void Function(String? deepLink)? onDeepLink;

  bool _initialized = false;
  Future<void>? _initInFlight;

  /// Whether [init] has completed successfully in this isolate.
  bool get isInitialized => _initialized;

  @override
  Future<void> init() async {
    if (_initialized) return;

    // Two overlapping callers must await the *same* work rather than both slip
    // past a plain boolean guard and run it twice. Duplicate channel creation
    // would be harmless here, but that `_x ??= await _init()` shape is the one
    // that left the encrypted database undecryptable earlier today, and "safe
    // to call repeatedly" ought to mean concurrently too.
    _initInFlight ??= _init();

    try {
      await _initInFlight;
      _initialized = true;
    } catch (_) {
      // Don't cache the failure -- let a later caller retry. A rejected future
      // left in this field would be handed to every subsequent caller, so a
      // single transient failure would make initialization permanently
      // impossible, and every further await of it is another unhandled error.
      //
      // The clear sits after an await on purpose. Doing it inside `_init` would
      // run *before* `_initInFlight ??= _init()` finished assigning whenever
      // `_init` throws ahead of its own first await -- which is exactly what a
      // failing clock does -- and would re-poison the field.
      _initInFlight = null;
      rethrow;
    }
  }

  /// The actual initialization. [init] owns both `_initialized` and
  /// `_initInFlight`, so the two can never disagree about whether this
  /// succeeded.
  Future<void> _init() async {
    // Before any scheduling: zonedSchedule takes a TZDateTime, and until a
    // local location is set `tz.local` is Etc/UTC, which would fire the weekly
    // summary two or three hours off in Egypt.
    tz_data.initializeTimeZones();
    tz.setLocalLocation(resolveLocalLocation(_now()));

    if (defaultTargetPlatform == TargetPlatform.android) {
      await _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings(_androidNotificationIcon),
        ),
        onDidReceiveNotificationResponse: _handleResponse,
      );

      await _reportLaunchingNotification();

      final AndroidFlutterLocalNotificationsPlugin? android = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();

      // One channel per category, so muting summaries in system settings does
      // not also mute an overspent envelope. Creating a channel that already
      // exists is a no-op on Android, which is what makes init repeatable --
      // and the no-op is total: importance, sound and vibration are fixed at
      // first creation and belong to the user from then on. Changing
      // `summaries` to a different Importance in a later release would have no
      // effect on any device that has already run this code once.
      for (final NotificationChannelId channel in NotificationChannelId.values) {
        await android?.createNotificationChannel(
          AndroidNotificationChannel(
            channel.id,
            channel.title,
            description: channel.description,
            importance: _importanceFor(channel),
          ),
        );
      }
    }
  }

  @override
  Future<bool> requestPermission() async {
    // POST_NOTIFICATIONS is an Android 13+ runtime permission. A denial is a
    // normal outcome, not an error: the app keeps working, silently.
    try {
      // Reporting a denial off Android is deliberate rather than a stub: with
      // initialization gated to Android below, a non-Android build genuinely
      // has no permission to hold. Spendora is Android-only because its
      // alerting is driven by bank SMS.
      if (defaultTargetPlatform != TargetPlatform.android) return false;

      final AndroidFlutterLocalNotificationsPlugin? android = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();

      // The `await` belongs *inside* the try: it is what turns a rejected
      // future into a catchable throw. Hoisting it out of the block -- the
      // obvious-looking cleanup -- would let the rejection escape and quietly
      // break the never-throws guarantee this method advertises.
      return await android?.requestNotificationsPermission() ?? false;
    } catch (_) {
      // Also covers the pre-init case, where the platform instance is unset.
      return false;
    }
  }

  @override
  Future<void> show(AppNotification notification) {
    _assertInitialized('show');
    return _plugin.show(
      id: notification.id,
      title: notification.title,
      body: notification.body,
      notificationDetails: _detailsFor(notification.channel),
      payload: notification.deepLink,
    );
  }

  @override
  Future<void> scheduleWeekly(
    AppNotification notification, {
    required int weekday,
    required int hour,
  }) {
    _assertInitialized('scheduleWeekly');
    return _plugin.zonedSchedule(
      id: notification.id,
      title: notification.title,
      body: notification.body,
      scheduledDate: nextWeeklyInstance(
        tz.TZDateTime.from(_now(), tz.local),
        weekday: weekday,
        hour: hour,
      ),
      notificationDetails: _detailsFor(notification.channel),
      // Exact alarms need SCHEDULE_EXACT_ALARM, a permission Google Play only
      // grants alarm-and-calendar apps. A summary that lands within the hour is
      // fine, so the app stays out of that review process entirely.
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      matchDateTimeComponents: DateTimeComponents.dayOfWeekAndTime,
      payload: notification.deepLink,
    );
  }

  @override
  Future<void> scheduleMonthly(
    AppNotification notification, {
    required int dayOfMonth,
    required int hour,
  }) {
    _assertInitialized('scheduleMonthly');
    // Debug-only, and deliberately stricter than the 1-31 the interface
    // accepts. A day above 28 does not repeat monthly at all (see
    // [nextMonthlyInstance]), and the only caller today uses day 1, so the
    // realistic way this argument goes above 28 is a settings screen handing
    // over whatever the user picked. Whoever eventually builds the
    // re-schedule-on-every-launch machinery that *does* make 29-31 work will
    // trip this on their first debug run, read why, and relax it on purpose --
    // which is the conversation worth forcing. A dartdoc paragraph does not
    // force it, as this review found.
    assert(
      dayOfMonth <= safeMonthlyDayOfMonth,
      'scheduleMonthly(dayOfMonth: $dayOfMonth) will not repeat monthly. '
      'Android matches the day-of-month of this one anchor date forever, so a '
      'day above $safeMonthlyDayOfMonth either sticks at a clamped day or '
      'skips February entirely. Restrict the choice to '
      '1-$safeMonthlyDayOfMonth, or re-schedule on every launch and relax '
      'this assert deliberately.',
    );
    return _plugin.zonedSchedule(
      id: notification.id,
      title: notification.title,
      body: notification.body,
      scheduledDate: nextMonthlyInstance(
        tz.TZDateTime.from(_now(), tz.local),
        dayOfMonth: dayOfMonth,
        hour: hour,
      ),
      notificationDetails: _detailsFor(notification.channel),
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      matchDateTimeComponents: DateTimeComponents.dayOfMonthAndTime,
      payload: notification.deepLink,
    );
  }

  @override
  Future<void> cancel(int id) {
    _assertInitialized('cancel');
    return _plugin.cancel(id: id);
  }

  /// Fails loudly in debug builds when [init] has not run in this isolate.
  ///
  /// Both consequences of skipping it are silent in release: `tz.local` is
  /// still `Etc/UTC`, so a schedule lands two or three hours early in Egypt,
  /// and the channel does not exist, so Android discards the post without
  /// raising anything. An assert turns the Task 13 background-isolate hazard --
  /// where init has to run *again* because none of this state is inherited --
  /// into a test failure rather than a field report about missing alerts.
  void _assertInitialized(String method) {
    assert(
      _initialized,
      'LocalNotificationService.$method called before init() completed. '
      'Channels would not exist and tz.local would still be UTC. '
      'A background isolate must call init() of its own.',
    );
  }

  void _handleResponse(NotificationResponse response) =>
      onDeepLink?.call(response.payload);

  /// Reports the notification that launched the app, if one did.
  ///
  /// `onDidReceiveNotificationResponse` only fires while the app is running.
  /// A tap that *starts* a dead app is not delivered through it at all -- the
  /// tap happened before there was a callback to receive it -- and is instead
  /// waiting in the launch details. Without this, a notification tapped from a
  /// cold start opens the app on Home and silently loses the link, which is the
  /// most common way anyone taps one of these: the summaries arrive on a
  /// Thursday evening and at the start of a month, precisely when the app has
  /// not been open.
  ///
  /// Failures are swallowed. This runs inside `init()`, and a launch detail
  /// that cannot be read is not a reason to leave the notification subsystem
  /// uninitialised -- that would cost every future alert to salvage one.
  Future<void> _reportLaunchingNotification() async {
    if (onDeepLink == null) return;

    try {
      final NotificationAppLaunchDetails? details =
          await _plugin.getNotificationAppLaunchDetails();
      if (details == null || !details.didNotificationLaunchApp) return;
      onDeepLink?.call(details.notificationResponse?.payload);
    } catch (error, stackTrace) {
      debugPrint('Spendora: could not read the launching notification: $error');
      debugPrintStack(stackTrace: stackTrace);
    }
  }

  NotificationDetails _detailsFor(NotificationChannelId channel) =>
      NotificationDetails(
        android: AndroidNotificationDetails(
          channel.id,
          channel.title,
          channelDescription: channel.description,
          importance: _importanceFor(channel),
          priority: _priorityFor(channel),
          icon: _androidNotificationIcon,
        ),
      );

  /// Summaries are recaps the user reads when they feel like it, so they land
  /// quietly; the other three are things the user asked to be told about.
  static Importance _importanceFor(NotificationChannelId channel) =>
      channel == NotificationChannelId.summaries
      ? Importance.low
      : Importance.defaultImportance;

  /// Pre-Android-8 equivalent of [_importanceFor]; devices below API 26 ignore
  /// channels and read the per-notification priority instead.
  static Priority _priorityFor(NotificationChannelId channel) =>
      channel == NotificationChannelId.summaries
      ? Priority.low
      : Priority.defaultPriority;
}

// ---------------------------------------------------------------------------
// Pure date helpers
// ---------------------------------------------------------------------------
//
// Public and free of plugin calls so they can be unit-tested against a fixed
// `from` instead of whatever today happens to be. Getting these wrong is the
// classic zonedSchedule bug: passing a slot that already went by today makes
// the notification fire immediately, or never.

/// The next moment at [hour] on [weekday], strictly after [from].
///
/// [weekday] is `DateTime.monday`..`DateTime.sunday`; both arguments are
/// clamped rather than rejected, because a corrupt preference row should still
/// produce a schedulable date.
///
/// Returns a time in `from.location` and keeps [hour] as the *local wall-clock*
/// hour: the calendar is walked in UTC and each candidate rebuilt from calendar
/// fields, so an autumn 25-hour day cannot slide the result to 12:00 or 14:00.
///
/// ## Spring-forward gaps are skipped, not absorbed
///
/// Egypt moves its clocks at midnight, so on that one date `hour: 0` is a
/// wall-clock time that does not exist and `TZDateTime` resolves it forward to
/// 01:00. Accepting that is worse than it looks: Android's repeat loop reads the
/// hour off the anchor date it was originally handed, so a user who picked
/// midnight in that window would get 01:00 *every week from then on*. A gap
/// candidate is therefore passed over in favour of the following week — one
/// missed delivery, once a year, in exchange for a recurrence that stays on the
/// requested hour. If no clean candidate turns up, the shifted one is returned
/// anyway, because a late alert still beats silence.
tz.TZDateTime nextWeeklyInstance(
  tz.TZDateTime from, {
  required int weekday,
  required int hour,
}) {
  final int targetWeekday = weekday.clamp(DateTime.monday, DateTime.sunday);
  final int targetHour = hour.clamp(0, 23);

  // Walked in UTC on purpose: adding 24 hours to a local midnight lands back on
  // the same date when the day is 25 hours long.
  DateTime date = DateTime.utc(from.year, from.month, from.day);
  date = date.add(Duration(days: (targetWeekday - date.weekday) % 7));

  tz.TZDateTime? gapCandidate;

  // Worst case is three tries: today's slot has already passed, and next week's
  // falls inside a daylight-saving gap.
  for (int week = 0; week < 3; week++) {
    final tz.TZDateTime candidate = tz.TZDateTime(
      from.location,
      date.year,
      date.month,
      date.day,
      targetHour,
    );
    if (candidate.isAfter(from)) {
      if (_isRequestedWallClock(candidate, date.day, targetHour)) {
        return candidate;
      }
      gapCandidate ??= candidate;
    }
    date = date.add(const Duration(days: 7));
  }

  // Unreachable: week 1 is always after `from`, so it either returned or filled
  // `gapCandidate`. `date` is still on `targetWeekday`, so even this path obeys
  // the contract above.
  return gapCandidate ??
      tz.TZDateTime(
        from.location,
        date.year,
        date.month,
        date.day,
        targetHour,
      );
}

/// The next moment at [hour] on day [dayOfMonth], strictly after [from].
///
/// A [dayOfMonth] the month is too short for is pulled back to that month's
/// last day, so day 31 in February means 28 February rather than rolling into
/// March. Spring-forward gaps are skipped in favour of the following month, for
/// the reason [nextWeeklyInstance] spells out.
///
/// ## A day above 28 does not repeat the way it reads
///
/// The clamp only governs the *first* delivery. Android's repeat loop walks
/// forward a day at a time until the day-of-month matches the day-of-month of
/// the anchor date it was originally handed, and never re-derives it, so:
///
/// * anchored in a short month, the clamp becomes permanent — a "31st" schedule
///   set up in February goes on firing on the 28th of every month;
/// * anchored in a 31-day month, February has no matching day at all, so the
///   loop walks straight past it and the alert lands roughly every *other*
///   month.
///
/// Neither is "the last day of every month", and no argument to this function
/// can make it so. A caller exposing a user-chosen day must therefore either
/// restrict the choice to 1-28, or re-schedule on every app launch so the
/// anchor is refreshed before it can drift. Task 11's month-start summary uses
/// day 1, where none of this applies.
tz.TZDateTime nextMonthlyInstance(
  tz.TZDateTime from, {
  required int dayOfMonth,
  required int hour,
}) {
  final int targetDay = dayOfMonth.clamp(1, 31);
  final int targetHour = hour.clamp(0, 23);

  int year = from.year;
  int month = from.month;
  tz.TZDateTime? gapCandidate;

  // Worst case is three tries: this month's slot has passed, and next month's
  // falls inside a daylight-saving gap.
  for (int step = 0; step < 3; step++) {
    final int day = _dayInMonth(year, month, targetDay);
    final tz.TZDateTime candidate = tz.TZDateTime(
      from.location,
      year,
      month,
      day,
      targetHour,
    );
    if (candidate.isAfter(from)) {
      if (_isRequestedWallClock(candidate, day, targetHour)) return candidate;
      gapCandidate ??= candidate;
    }

    month++;
    if (month > 12) {
      month = 1;
      year++;
    }
  }

  // Unreachable, for the same reason as in [nextWeeklyInstance]. Clamped like
  // every other path so it cannot contradict the contract above.
  return gapCandidate ??
      tz.TZDateTime(
        from.location,
        year,
        month,
        _dayInMonth(year, month, targetDay),
        targetHour,
      );
}

/// Best guess at the device's IANA time zone.
///
/// The `timezone` package cannot read the device zone and Spendora does not
/// pull in `flutter_timezone` for it, so this reconstructs it from what
/// `DateTime` exposes:
///
/// 1. `timeZoneName` on the off-chance it is already an IANA id;
/// 2. a zone whose current abbreviation *and* offset both match — this is what
///    normally succeeds, e.g. `EET`/+02:00 finding `Africa/Cairo`;
/// 3. any zone at the same offset, which may disagree about future
///    daylight-saving transitions but is right today;
/// 4. UTC, so scheduling still works rather than throwing.
///
/// The consequence of landing on a same-offset-but-different-DST-rules zone is
/// a summary an hour early or late for part of the year. Task 20's on-device
/// pass is where that would show up; adding `flutter_timezone` is the fix if it
/// ever does.
tz.Location resolveLocalLocation(DateTime now) {
  final String name = now.timeZoneName;
  final Duration offset = now.timeZoneOffset;
  final Map<String, tz.Location> locations = tz.timeZoneDatabase.locations;

  final tz.Location? exact = locations[name];
  if (exact != null) return exact;

  tz.Location? offsetOnlyMatch;
  for (final tz.Location location in locations.values) {
    final tz.TZDateTime there = tz.TZDateTime.from(now, location);
    if (there.timeZoneOffset != offset) continue;
    if (there.timeZoneName == name) return location;
    offsetOnlyMatch ??= location;
  }
  return offsetOnlyMatch ?? tz.UTC;
}

/// Whether [candidate] really is [hour] on day [day].
///
/// It is not when the wall-clock time asked for does not exist — the hour a
/// spring-forward skips — because `TZDateTime` resolves such a time forward to
/// the next real instant instead of reporting the problem.
bool _isRequestedWallClock(tz.TZDateTime candidate, int day, int hour) =>
    candidate.hour == hour && candidate.day == day;

/// [dayOfMonth], pulled back to the last day of that month if it overshoots.
int _dayInMonth(int year, int month, int dayOfMonth) {
  final int lastDay = _daysInMonth(year, month);
  return dayOfMonth < lastDay ? dayOfMonth : lastDay;
}

/// Number of days in [month] of [year], leap years included.
int _daysInMonth(int year, int month) => DateTime.utc(year, month + 1, 0).day;
