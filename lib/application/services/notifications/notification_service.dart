/// Delivery boundary for local notifications.
library;

import 'app_notification.dart';

/// Highest day of the month a repeating monthly alert can be pinned to.
///
/// Above this the schedule stops being monthly: the platform matches the
/// day-of-month of the single anchor date it was handed, so a 29th, 30th or
/// 31st either sticks at whatever day the anchor month could offer or skips
/// February outright. `nextMonthlyInstance` documents the mechanics.
///
/// Callers that let the user pick a day should clamp to this. The real
/// implementation asserts on it in debug builds.
const int safeMonthlyDayOfMonth = 28;

/// Delivers local notifications.
///
/// Abstract so that everything upstream — the budget alert evaluator's
/// callers, SMS ingestion, the summary scheduler, the background scan — can be
/// tested against `FakeNotificationService` and assert which alerts *would*
/// fire, without a platform channel or a device. `LocalNotificationService` is
/// the real `flutter_local_notifications` implementation.
///
/// ## This layer holds no policy
///
/// The service delivers what it is handed and nothing more. It does **not**
/// read `UserPreferences`, and it must never learn how to:
///
/// * check the four per-category on/off preferences (budget alerts, income,
///   needs-review, summaries) — the caller decides whether to call at all;
/// * apply the `genericNotifications` privacy flag — the caller decides
///   whether [AppNotification.body] may name an amount or a merchant, and
///   composes the string accordingly;
/// * de-duplicate, rate-limit, or decide that an alert is stale — that is the
///   evaluator's and the caller's business.
///
/// Pushing any of that down here would make the decision untestable without
/// the plugin, which is the exact problem this interface exists to avoid.
///
/// ## Lifecycle
///
/// [init] must complete before [show], [scheduleWeekly], [scheduleMonthly] or
/// [cancel] are called: it creates the Android channels the alerts are posted
/// on and sets the time zone the schedule calculations depend on. It is
/// per-isolate state, so a background isolate has to call [init] again even
/// though the UI isolate already did.
///
/// Getting that wrong is invisible at runtime rather than loud — Android
/// discards a notification posted to a channel it has never been told about,
/// and an unset time zone puts every schedule hours early — so the real
/// implementation asserts on it in debug builds.
abstract class NotificationService {
  /// Creates channels and initializes the plugin. Safe to call repeatedly.
  Future<void> init();

  /// Asks for notification permission. Returns false if denied.
  ///
  /// Never throws: a denied or unavailable permission leaves the app running
  /// normally, just silent.
  Future<bool> requestPermission();

  /// Shows an alert now.
  Future<void> show(AppNotification notification);

  /// Schedules a repeating weekly alert.
  ///
  /// [weekday] follows `DateTime.monday`..`DateTime.sunday` (1-7) and [hour]
  /// is a 24-hour local hour. The first delivery is the next occurrence of
  /// that slot; it then repeats every week until cancelled.
  Future<void> scheduleWeekly(
    AppNotification notification, {
    required int weekday,
    required int hour,
  });

  /// Schedules a repeating monthly alert on a given day of the month.
  ///
  /// [dayOfMonth] is 1-31 and [hour] is a 24-hour local hour.
  ///
  /// A [dayOfMonth] above [safeMonthlyDayOfMonth] does not repeat the way it
  /// reads: the platform matches the day-of-month of the anchor date it was
  /// handed, so such a schedule either sticks at a clamped day or skips
  /// February outright. A caller exposing a user-chosen day must clamp it or
  /// re-schedule on every launch. See `nextMonthlyInstance` for the full
  /// account; the real implementation asserts on it in debug builds.
  Future<void> scheduleMonthly(
    AppNotification notification, {
    required int dayOfMonth,
    required int hour,
  });

  /// Cancels a scheduled or shown alert by id.
  ///
  /// Only works because ids are stable across runs — see
  /// [notificationIdForKey].
  Future<void> cancel(int id);
}
