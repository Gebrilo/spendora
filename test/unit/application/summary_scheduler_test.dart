import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/services/notifications/app_notification.dart';
import 'package:spendora/application/services/notifications/fake_notification_service.dart';
import 'package:spendora/application/services/notifications/summary_scheduler.dart';
import 'package:spendora/domain/entities/user_preferences.dart';

/// The two scheduled summaries are the only alerts registered with the OS ahead
/// of time, so *when* they are registered for matters as much as what they say.
/// The assertions below therefore go through `scheduleCalls`, which carries the
/// weekday / day-of-month / hour, rather than `scheduled`, which carries only
/// the notifications.
void main() {
  UserPreferences prefs({required bool notifySummary}) => UserPreferences(
    notifySummary: notifySummary,
    updatedAt: DateTime.utc(2026, 8, 19),
  );

  // Spelled out in full rather than read off SummaryScheduler's own constants:
  // a test referencing those would pass no matter what the copy said. The copy
  // is fixed at registration time and cannot carry a live figure, so pinning
  // the exact strings here is deliberate - a body interpolating an amount
  // should break this test.
  const AppNotification expectedWeekly = AppNotification(
    id: weeklySummaryNotificationId,
    channel: NotificationChannelId.summaries,
    title: 'Your weekly summary',
    body: 'See where your money went this week.',
    deepLink: '/insights',
  );

  const AppNotification expectedMonthStart = AppNotification(
    id: monthStartSummaryNotificationId,
    channel: NotificationChannelId.summaries,
    title: 'New budget month',
    body: 'Allocate your envelopes for the month ahead.',
    deepLink: '/envelopes',
  );

  const RecordedSchedule expectedWeeklySchedule = RecordedSchedule.weekly(
    expectedWeekly,
    weekday: DateTime.thursday,
    hour: 18,
  );

  const RecordedSchedule expectedMonthStartSchedule = RecordedSchedule.monthly(
    expectedMonthStart,
    dayOfMonth: 1,
    hour: 9,
  );

  late FakeNotificationService notifications;
  late SummaryScheduler scheduler;

  setUp(() {
    notifications = FakeNotificationService();
    scheduler = SummaryScheduler(notifications);
  });

  group('SummaryScheduler.reschedule when summaries are enabled', () {
    test('registers exactly the weekly and the month-start summary', () async {
      await scheduler.reschedule(prefs(notifySummary: true));

      expect(notifications.scheduleCalls, <RecordedSchedule>[
        expectedWeeklySchedule,
        expectedMonthStartSchedule,
      ]);
    });

    test('puts the weekly recap on Thursday at 18:00 on the summaries channel',
        () async {
      await scheduler.reschedule(prefs(notifySummary: true));

      final RecordedSchedule weekly = notifications.scheduleCalls.singleWhere(
        (RecordedSchedule call) => call.isWeekly,
      );

      expect(weekly.notification.id, weeklySummaryNotificationId);
      expect(weekly.notification.id, 1001);
      expect(weekly.notification.channel, NotificationChannelId.summaries);
      expect(weekly.weekday, DateTime.thursday);
      expect(weekly.hour, 18);
      expect(weekly.dayOfMonth, isNull);
    });

    test('puts the allocation reminder on day 1 at 09:00 on the summaries '
        'channel', () async {
      await scheduler.reschedule(prefs(notifySummary: true));

      final RecordedSchedule monthly = notifications.scheduleCalls.singleWhere(
        (RecordedSchedule call) => !call.isWeekly,
      );

      expect(monthly.notification.id, monthStartSummaryNotificationId);
      expect(monthly.notification.id, 1002);
      expect(monthly.notification.channel, NotificationChannelId.summaries);
      expect(monthly.dayOfMonth, 1);
      expect(monthly.hour, 9);
      expect(monthly.weekday, isNull);
    });

    test('sets the deep links the two summaries open', () async {
      await scheduler.reschedule(prefs(notifySummary: true));

      expect(
        notifications.scheduled.map((AppNotification n) => n.deepLink).toList(),
        <String>['/insights', '/envelopes'],
      );
    });

    test('carries no figures in either body, because the OS freezes the copy',
        () async {
      await scheduler.reschedule(prefs(notifySummary: true));

      final RegExp digit = RegExp(r'\d');
      for (final AppNotification notification in notifications.scheduled) {
        expect(
          notification.body,
          isNot(contains(digit)),
          reason: 'zonedSchedule repeats the body verbatim forever, so a '
              'number in it would go stale after the first delivery',
        );
        expect(notification.title, isNot(contains(digit)));
      }
    });

    test('cancels both ids before registering, so no stale schedule survives',
        () async {
      await scheduler.reschedule(prefs(notifySummary: true));

      expect(notifications.cancelled, <int>[
        weeklySummaryNotificationId,
        monthStartSummaryNotificationId,
      ]);
    });

    test('shows nothing immediately', () async {
      await scheduler.reschedule(prefs(notifySummary: true));

      expect(notifications.shown, isEmpty);
    });
  });

  group('SummaryScheduler.reschedule when summaries are disabled', () {
    test('cancels both ids and registers nothing', () async {
      await scheduler.reschedule(prefs(notifySummary: false));

      expect(notifications.cancelled, <int>[
        weeklySummaryNotificationId,
        monthStartSummaryNotificationId,
      ]);
      expect(notifications.scheduleCalls, isEmpty);
      expect(notifications.scheduled, isEmpty);
      expect(notifications.shown, isEmpty);
    });
  });

  group('SummaryScheduler.reschedule is idempotent', () {
    test('two enabled calls leave two live schedules, not four', () async {
      await scheduler.reschedule(prefs(notifySummary: true));
      // The first call's cancels are deliberately left on the record: clearing
      // them would hide whether the second call cancelled at all.
      await scheduler.reschedule(prefs(notifySummary: true));

      // Four registrations were made in total, but each pair was preceded by a
      // cancel of the same two ids, so only the last two are live.
      expect(notifications.scheduleCalls, hasLength(4));
      expect(notifications.scheduleCalls.sublist(2), <RecordedSchedule>[
        expectedWeeklySchedule,
        expectedMonthStartSchedule,
      ]);
      expect(notifications.cancelled, <int>[
        weeklySummaryNotificationId,
        monthStartSummaryNotificationId,
        weeklySummaryNotificationId,
        monthStartSummaryNotificationId,
      ]);
    });

    test('the second call cancels before it re-registers', () async {
      await scheduler.reschedule(prefs(notifySummary: true));
      notifications.reset();

      await scheduler.reschedule(prefs(notifySummary: true));

      expect(notifications.cancelled, <int>[
        weeklySummaryNotificationId,
        monthStartSummaryNotificationId,
      ]);
      expect(notifications.scheduleCalls, <RecordedSchedule>[
        expectedWeeklySchedule,
        expectedMonthStartSchedule,
      ]);
    });

    test('repeated disabled calls stay silent', () async {
      await scheduler.reschedule(prefs(notifySummary: false));
      await scheduler.reschedule(prefs(notifySummary: false));

      expect(notifications.scheduleCalls, isEmpty);
      expect(notifications.cancelled, hasLength(4));
    });
  });

  group('SummaryScheduler.reschedule follows the preference as it changes', () {
    test('enabled then disabled leaves nothing scheduled after the cancel',
        () async {
      await scheduler.reschedule(prefs(notifySummary: true));
      notifications.reset();

      await scheduler.reschedule(prefs(notifySummary: false));

      expect(notifications.cancelled, <int>[
        weeklySummaryNotificationId,
        monthStartSummaryNotificationId,
      ]);
      expect(notifications.scheduleCalls, isEmpty);
    });

    test('enabled, disabled, then enabled again ends with both summaries live',
        () async {
      await scheduler.reschedule(prefs(notifySummary: true));
      await scheduler.reschedule(prefs(notifySummary: false));
      notifications.reset();

      await scheduler.reschedule(prefs(notifySummary: true));

      expect(notifications.scheduleCalls, <RecordedSchedule>[
        expectedWeeklySchedule,
        expectedMonthStartSchedule,
      ]);
      expect(notifications.cancelled, <int>[
        weeklySummaryNotificationId,
        monthStartSummaryNotificationId,
      ]);
    });
  });

  group('SummaryScheduler reads nothing but notifySummary', () {
    test('genericNotifications does not change the static copy', () async {
      final UserPreferences private = UserPreferences(
        notifySummary: true,
        genericNotifications: true,
        updatedAt: DateTime.utc(2026, 8, 19),
      );

      await scheduler.reschedule(private);

      // Nothing to redact: the copy names no amount, merchant or envelope, so
      // the privacy flag has no bearing on it and the schedules are identical
      // to the non-private case.
      expect(notifications.scheduleCalls, <RecordedSchedule>[
        expectedWeeklySchedule,
        expectedMonthStartSchedule,
      ]);
    });

    test('the other three notification preferences are irrelevant here',
        () async {
      final UserPreferences onlySummaries = UserPreferences(
        notifySummary: true,
        notifyEnvelopeThreshold: false,
        notifySalary: false,
        notifyNeedsReview: false,
        updatedAt: DateTime.utc(2026, 8, 19),
      );

      await scheduler.reschedule(onlySummaries);

      expect(notifications.scheduleCalls, <RecordedSchedule>[
        expectedWeeklySchedule,
        expectedMonthStartSchedule,
      ]);
    });

    test('does not initialize the service or ask for permission itself',
        () async {
      await scheduler.reschedule(prefs(notifySummary: true));

      // Both are the caller's job: LocalNotificationService asserts init() has
      // run before scheduleWeekly / scheduleMonthly / cancel, so production
      // must await it before reaching this class.
      expect(notifications.initialized, isFalse);
      expect(notifications.permissionRequests, 0);
    });
  });
}
