/// `flutter_local_notifications` implementation of [NotificationService].
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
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

  /// Whether [init] has completed successfully in this isolate.
  bool get isInitialized => _initialized;

  @override
  Future<void> init() async {
    if (_initialized) return;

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

      final AndroidFlutterLocalNotificationsPlugin? android = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();

      // One channel per category, so muting summaries in system settings does
      // not also mute an overspent envelope. Creating a channel that already
      // exists is a no-op on Android, which is what makes init repeatable.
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

    _initialized = true;
  }

  @override
  Future<bool> requestPermission() async {
    // POST_NOTIFICATIONS is an Android 13+ runtime permission. A denial is a
    // normal outcome, not an error: the app keeps working, silently.
    try {
      if (defaultTargetPlatform != TargetPlatform.android) return false;

      final AndroidFlutterLocalNotificationsPlugin? android = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();

      return await android?.requestNotificationsPermission() ?? false;
    } catch (_) {
      // Also covers the pre-init case, where the platform instance is unset.
      return false;
    }
  }

  @override
  Future<void> show(AppNotification notification) => _plugin.show(
    id: notification.id,
    title: notification.title,
    body: notification.body,
    notificationDetails: _detailsFor(notification.channel),
    payload: notification.deepLink,
  );

  @override
  Future<void> scheduleWeekly(
    AppNotification notification, {
    required int weekday,
    required int hour,
  }) => _plugin.zonedSchedule(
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

  @override
  Future<void> scheduleMonthly(
    AppNotification notification, {
    required int dayOfMonth,
    required int hour,
  }) => _plugin.zonedSchedule(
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

  @override
  Future<void> cancel(int id) => _plugin.cancel(id: id);

  void _handleResponse(NotificationResponse response) =>
      onDeepLink?.call(response.payload);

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
/// Returns a time in `from.location`, so the caller's chosen hour is the local
/// wall-clock hour on both sides of a daylight-saving transition.
tz.TZDateTime nextWeeklyInstance(
  tz.TZDateTime from, {
  required int weekday,
  required int hour,
}) {
  final int targetWeekday = weekday.clamp(DateTime.monday, DateTime.sunday);
  final int targetHour = hour.clamp(0, 23);

  tz.TZDateTime candidate = tz.TZDateTime(
    from.location,
    from.year,
    from.month,
    from.day,
    targetHour,
  );

  // Seven steps is the worst case: today already matched but the hour passed.
  for (int step = 0; step < 7; step++) {
    if (candidate.weekday == targetWeekday && candidate.isAfter(from)) {
      return candidate;
    }
    candidate = _atHourOnDayAfter(candidate, targetHour);
  }
  return candidate;
}

/// The next moment at [hour] on day [dayOfMonth], strictly after [from].
///
/// A [dayOfMonth] the month is too short for is pulled back to that month's
/// last day, so 31 means "the 28th" in February rather than rolling into March.
tz.TZDateTime nextMonthlyInstance(
  tz.TZDateTime from, {
  required int dayOfMonth,
  required int hour,
}) {
  final int targetDay = dayOfMonth.clamp(1, 31);
  final int targetHour = hour.clamp(0, 23);

  int year = from.year;
  int month = from.month;

  // Two steps is the worst case: this month's slot has passed, so it is next
  // month's. The third iteration exists only so a bug cannot loop forever.
  for (int step = 0; step < 3; step++) {
    final int day = targetDay <= _daysInMonth(year, month)
        ? targetDay
        : _daysInMonth(year, month);
    final tz.TZDateTime candidate = tz.TZDateTime(
      from.location,
      year,
      month,
      day,
      targetHour,
    );
    if (candidate.isAfter(from)) return candidate;

    month++;
    if (month > 12) {
      month = 1;
      year++;
    }
  }
  return tz.TZDateTime(from.location, year, month, targetDay, targetHour);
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

/// [from]'s calendar day plus one, rebuilt at [hour] in the same location.
///
/// The day is advanced in UTC on purpose. Adding 24 hours to a local time is
/// wrong across a daylight-saving boundary — on a 25-hour day, midnight plus a
/// day is 23:00 of the *same* date — and rebuilding from the calendar fields
/// also keeps the wall-clock hour fixed instead of letting it drift by one.
tz.TZDateTime _atHourOnDayAfter(tz.TZDateTime from, int hour) {
  final DateTime nextDay = DateTime.utc(
    from.year,
    from.month,
    from.day,
  ).add(const Duration(days: 1));
  return tz.TZDateTime(
    from.location,
    nextDay.year,
    nextDay.month,
    nextDay.day,
    hour,
  );
}

/// Number of days in [month] of [year], leap years included.
int _daysInMonth(int year, int month) => DateTime.utc(year, month + 1, 0).day;
