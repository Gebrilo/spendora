/// In-memory [NotificationService] used by tests.
library;

import 'app_notification.dart';
import 'notification_service.dart';

/// One [NotificationService.scheduleWeekly] or
/// [NotificationService.scheduleMonthly] call, with its timing arguments.
///
/// [FakeNotificationService.scheduled] records only the notifications; this
/// keeps the *when*, which is the whole substance of a scheduled summary.
class RecordedSchedule {
  /// Records a weekly schedule.
  const RecordedSchedule.weekly(
    this.notification, {
    required this.weekday,
    required this.hour,
  }) : dayOfMonth = null;

  /// Records a monthly schedule.
  const RecordedSchedule.monthly(
    this.notification, {
    required this.dayOfMonth,
    required this.hour,
  }) : weekday = null;

  /// The alert that was scheduled.
  final AppNotification notification;

  /// `DateTime.monday`..`DateTime.sunday`, or null for a monthly schedule.
  final int? weekday;

  /// Day of the month, or null for a weekly schedule.
  final int? dayOfMonth;

  /// 24-hour local hour.
  final int hour;

  /// Whether this came from [NotificationService.scheduleWeekly].
  bool get isWeekly => weekday != null;
}

/// A [NotificationService] that records calls instead of delivering them.
///
/// ## Why this lives in `lib/` and not `test/`
///
/// It is test-support code shipped inside the application package, which
/// normally deserves a hard look. It stays here deliberately:
///
/// * Several unrelated test files across `test/unit/...` and
///   `test/integration/...` consume it. From `test/` each of them would reach
///   it through a different `../../..` chain that breaks the moment a test
///   file moves; from `lib/` they all share one
///   `package:spendora/application/services/notifications/...` URI.
/// * It costs nothing in the shipped app. Dart's AOT compiler only compiles
///   what is reachable from `main()`, and nothing under `lib/` imports this
///   file — only tests do — so the class is tree-shaken out of the release
///   binary entirely rather than merely being dead weight inside it.
/// * It is also directly useful for a debug-only manual trigger, which a file
///   under `test/` could not be.
///
/// Note that `test/test_utils/test_helpers.dart` sets the opposite precedent
/// for widget helpers; the difference is that those have exactly one consumer
/// directory, and these fakes have many.
class FakeNotificationService implements NotificationService {
  /// Alerts passed to [show], in call order.
  final List<AppNotification> shown = <AppNotification>[];

  /// Alerts passed to [scheduleWeekly] or [scheduleMonthly], in call order.
  final List<AppNotification> scheduled = <AppNotification>[];

  /// Ids passed to [cancel], in call order.
  final List<int> cancelled = <int>[];

  /// The timing arguments behind each entry of [scheduled].
  final List<RecordedSchedule> scheduleCalls = <RecordedSchedule>[];

  /// What [requestPermission] should answer. Set false to simulate denial.
  bool permissionGranted = true;

  /// Whether [init] has been called.
  bool initialized = false;

  /// How many times [requestPermission] has been called.
  int permissionRequests = 0;

  @override
  Future<void> init() async {
    initialized = true;
  }

  @override
  Future<bool> requestPermission() async {
    permissionRequests++;
    return permissionGranted;
  }

  @override
  Future<void> show(AppNotification notification) async {
    shown.add(notification);
  }

  @override
  Future<void> scheduleWeekly(
    AppNotification notification, {
    required int weekday,
    required int hour,
  }) async {
    scheduled.add(notification);
    scheduleCalls.add(
      RecordedSchedule.weekly(notification, weekday: weekday, hour: hour),
    );
  }

  @override
  Future<void> scheduleMonthly(
    AppNotification notification, {
    required int dayOfMonth,
    required int hour,
  }) async {
    scheduled.add(notification);
    scheduleCalls.add(
      RecordedSchedule.monthly(
        notification,
        dayOfMonth: dayOfMonth,
        hour: hour,
      ),
    );
  }

  @override
  Future<void> cancel(int id) async {
    cancelled.add(id);
  }

  /// Forgets every recorded call, keeping [permissionGranted] as configured.
  void reset() {
    shown.clear();
    scheduled.clear();
    cancelled.clear();
    scheduleCalls.clear();
    permissionRequests = 0;
    initialized = false;
  }
}
