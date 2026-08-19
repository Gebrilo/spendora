import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/services/notifications/app_notification.dart';
import 'package:spendora/application/services/notifications/fake_notification_service.dart';

/// Tasks 8-13 assert their alerting behaviour entirely through
/// [FakeNotificationService], so a bug in the fake would silently invalidate
/// all of those tests. These cover the recording contract itself.
void main() {
  const AppNotification groceries = AppNotification(
    id: 100001,
    channel: NotificationChannelId.budgetAlerts,
    title: 'Groceries is nearly spent',
    body: '85% of the budget used',
    deepLink: '/envelopes/groceries',
  );

  const AppNotification weekly = AppNotification(
    id: weeklySummaryNotificationId,
    channel: NotificationChannelId.summaries,
    title: 'Your week in numbers',
    body: 'Tap to see where the money went',
  );

  group('FakeNotificationService', () {
    test('starts empty and uninitialized', () {
      final FakeNotificationService service = FakeNotificationService();

      expect(service.initialized, isFalse);
      expect(service.shown, isEmpty);
      expect(service.scheduled, isEmpty);
      expect(service.cancelled, isEmpty);
      expect(service.scheduleCalls, isEmpty);
    });

    test('init flips initialized', () async {
      final FakeNotificationService service = FakeNotificationService();

      await service.init();

      expect(service.initialized, isTrue);
    });

    test('show records the notification in call order', () async {
      final FakeNotificationService service = FakeNotificationService();

      await service.show(groceries);
      await service.show(weekly);

      expect(service.shown, <AppNotification>[groceries, weekly]);
      expect(service.shown.first.deepLink, '/envelopes/groceries');
      expect(service.scheduled, isEmpty);
    });

    test('show does not require init', () async {
      // The fake never gates on init; only the real service does. Keeping the
      // fake permissive means a Task 8+ test can exercise a single alert
      // without ceremony.
      final FakeNotificationService service = FakeNotificationService();

      await service.show(groceries);

      expect(service.shown, hasLength(1));
      expect(service.initialized, isFalse);
    });

    test('scheduleWeekly records the notification and its slot', () async {
      final FakeNotificationService service = FakeNotificationService();

      await service.scheduleWeekly(weekly, weekday: DateTime.sunday, hour: 9);

      expect(service.scheduled, <AppNotification>[weekly]);
      expect(service.shown, isEmpty);
      expect(service.scheduleCalls, hasLength(1));

      final RecordedSchedule call = service.scheduleCalls.single;
      expect(call.notification, weekly);
      expect(call.isWeekly, isTrue);
      expect(call.weekday, DateTime.sunday);
      expect(call.hour, 9);
      expect(call.dayOfMonth, isNull);
    });

    test('scheduleMonthly records the notification and its slot', () async {
      final FakeNotificationService service = FakeNotificationService();

      await service.scheduleMonthly(weekly, dayOfMonth: 1, hour: 10);

      expect(service.scheduled, <AppNotification>[weekly]);
      expect(service.scheduleCalls, hasLength(1));

      final RecordedSchedule call = service.scheduleCalls.single;
      expect(call.isWeekly, isFalse);
      expect(call.dayOfMonth, 1);
      expect(call.hour, 10);
      expect(call.weekday, isNull);
    });

    test('weekly and monthly schedules share the scheduled list in order',
        () async {
      final FakeNotificationService service = FakeNotificationService();

      await service.scheduleWeekly(weekly, weekday: DateTime.sunday, hour: 9);
      await service.scheduleMonthly(groceries, dayOfMonth: 1, hour: 10);

      expect(service.scheduled, <AppNotification>[weekly, groceries]);
      expect(
        service.scheduleCalls.map((RecordedSchedule c) => c.isWeekly),
        <bool>[true, false],
      );
    });

    test('cancel records ids in call order, duplicates included', () async {
      final FakeNotificationService service = FakeNotificationService();

      await service.cancel(weeklySummaryNotificationId);
      await service.cancel(monthStartSummaryNotificationId);
      await service.cancel(weeklySummaryNotificationId);

      expect(service.cancelled, <int>[1001, 1002, 1001]);
    });

    test('requestPermission returns true by default and counts calls',
        () async {
      final FakeNotificationService service = FakeNotificationService();

      expect(await service.requestPermission(), isTrue);
      expect(await service.requestPermission(), isTrue);
      expect(service.permissionRequests, 2);
    });

    test('requestPermission honours a denied permissionGranted', () async {
      final FakeNotificationService service = FakeNotificationService()
        ..permissionGranted = false;

      expect(await service.requestPermission(), isFalse);
      expect(service.permissionRequests, 1);
    });

    test('reset clears recordings but keeps permissionGranted', () async {
      final FakeNotificationService service = FakeNotificationService()
        ..permissionGranted = false;
      await service.init();
      await service.show(groceries);
      await service.scheduleWeekly(weekly, weekday: DateTime.sunday, hour: 9);
      await service.cancel(1001);
      await service.requestPermission();

      service.reset();

      expect(service.shown, isEmpty);
      expect(service.scheduled, isEmpty);
      expect(service.scheduleCalls, isEmpty);
      expect(service.cancelled, isEmpty);
      expect(service.permissionRequests, 0);
      expect(service.initialized, isFalse);
      expect(service.permissionGranted, isFalse);
    });
  });

  group('notification ids', () {
    test('reserved summary ids are the values Task 11 expects', () {
      expect(weeklySummaryNotificationId, 1001);
      expect(monthStartSummaryNotificationId, 1002);
    });

    test('every reserved id sits inside the reserved block', () {
      for (final int id in <int>[
        weeklySummaryNotificationId,
        monthStartSummaryNotificationId,
        needsReviewNotificationId,
        salaryDetectedNotificationId,
      ]) {
        expect(
          id,
          inInclusiveRange(reservedNotificationIdMin, reservedNotificationIdMax),
        );
      }
    });

    test('reserved ids are distinct', () {
      final Set<int> ids = <int>{
        weeklySummaryNotificationId,
        monthStartSummaryNotificationId,
        needsReviewNotificationId,
        salaryDetectedNotificationId,
      };

      expect(ids, hasLength(4));
    });

    test('derived ids never collide with the reserved block', () {
      for (int i = 0; i < 500; i++) {
        final int id = notificationIdForEnvelope('envelope-$i');
        expect(
          id,
          inInclusiveRange(derivedNotificationIdMin, derivedNotificationIdMax),
        );
        expect(id, greaterThan(reservedNotificationIdMax));
      }
    });

    test('the same envelope id always maps to the same notification id', () {
      const String uuid = '5f6d1c0e-9a2b-4c3d-8e7f-1a2b3c4d5e6f';

      expect(notificationIdForEnvelope(uuid), notificationIdForEnvelope(uuid));
    });

    test('different envelopes get different ids', () {
      // The real failure this guards: one shared id would mean the Fuel
      // warning silently replaces the Groceries warning.
      final Set<int> ids = <int>{
        for (final String name in <String>[
          'groceries',
          'fuel',
          'rent',
          'transport',
          'savings',
        ])
          notificationIdForEnvelope(name),
      };

      expect(ids, hasLength(5));
    });

    test('derived ids are the exact FNV-1a values, pinned against drift', () {
      // Hard-coded expectations on purpose: if the hash implementation ever
      // changes, previously scheduled notifications become uncancellable, so
      // the change must break a test rather than ship quietly.
      expect(notificationIdForKey(''), 100000 + 0x811c9dc5 % 900000);
      expect(notificationIdForKey('a'), 202220);
      expect(notificationIdForEnvelope('groceries'), 802380);
    });

    test('envelope keys are namespaced away from raw keys', () {
      expect(
        notificationIdForEnvelope('groceries'),
        isNot(notificationIdForKey('groceries')),
      );
      expect(
        notificationIdForEnvelope('groceries'),
        notificationIdForKey('envelope:groceries'),
      );
    });
  });

  group('AppNotification equality', () {
    test('two separately constructed identical alerts are equal', () {
      // Without Equatable this passes only for the same `const` instance, so a
      // downstream test writing its expectation out by hand would fail on
      // identity with a diff that says nothing.
      final AppNotification first = AppNotification(
        id: notificationIdForEnvelope('groceries'),
        channel: NotificationChannelId.budgetAlerts,
        title: 'Groceries is nearly spent',
        body: '85% of the budget used',
        deepLink: '/envelopes/groceries',
      );
      final AppNotification second = AppNotification(
        id: notificationIdForEnvelope('groceries'),
        channel: NotificationChannelId.budgetAlerts,
        title: 'Groceries is nearly spent',
        body: '85% of the budget used',
        deepLink: '/envelopes/groceries',
      );

      expect(first, second);
      expect(first.hashCode, second.hashCode);
      expect(<AppNotification>{first, second}, hasLength(1));
    });

    test('a null deepLink is part of the value, not ignored', () {
      const AppNotification withLink = AppNotification(
        id: 1,
        channel: NotificationChannelId.review,
        title: 't',
        body: 'b',
        deepLink: '/transactions/review',
      );
      const AppNotification withoutLink = AppNotification(
        id: 1,
        channel: NotificationChannelId.review,
        title: 't',
        body: 'b',
      );

      expect(withLink, isNot(withoutLink));
    });

    test('every field participates in equality', () {
      const AppNotification base = AppNotification(
        id: 1,
        channel: NotificationChannelId.review,
        title: 't',
        body: 'b',
      );

      expect(
        base,
        isNot(
          const AppNotification(
            id: 2,
            channel: NotificationChannelId.review,
            title: 't',
            body: 'b',
          ),
        ),
      );
      expect(
        base,
        isNot(
          const AppNotification(
            id: 1,
            channel: NotificationChannelId.income,
            title: 't',
            body: 'b',
          ),
        ),
      );
      expect(
        base,
        isNot(
          const AppNotification(
            id: 1,
            channel: NotificationChannelId.review,
            title: 'other',
            body: 'b',
          ),
        ),
      );
      expect(
        base,
        isNot(
          const AppNotification(
            id: 1,
            channel: NotificationChannelId.review,
            title: 't',
            body: 'other',
          ),
        ),
      );
    });

    test('toString names the fields so a failed expect is readable', () {
      const AppNotification alert = AppNotification(
        id: 1001,
        channel: NotificationChannelId.summaries,
        title: 'Your week in numbers',
        body: 'b',
      );

      expect(alert.toString(), contains('1001'));
      expect(alert.toString(), contains('Your week in numbers'));
    });

    test('a recorded schedule compares by notification and timing', () async {
      final FakeNotificationService service = FakeNotificationService();
      await service.scheduleWeekly(weekly, weekday: DateTime.sunday, hour: 9);

      expect(
        service.scheduleCalls.single,
        RecordedSchedule.weekly(weekly, weekday: DateTime.sunday, hour: 9),
      );
      expect(
        service.scheduleCalls.single,
        isNot(RecordedSchedule.weekly(weekly, weekday: DateTime.monday, hour: 9)),
      );
      expect(
        service.scheduleCalls.single,
        isNot(RecordedSchedule.monthly(weekly, dayOfMonth: 1, hour: 9)),
      );
    });
  });

  group('NotificationChannelId', () {
    test('channel ids are unique and stable strings', () {
      expect(
        NotificationChannelId.values.map((NotificationChannelId c) => c.id),
        <String>['budget_alerts', 'income', 'review', 'summaries'],
      );
    });

    test('every channel carries a name and description for system settings',
        () {
      for (final NotificationChannelId channel
          in NotificationChannelId.values) {
        expect(channel.title, isNotEmpty);
        expect(channel.description, isNotEmpty);
      }
    });
  });
}
