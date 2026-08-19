import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/services/notifications/local_notification_service.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

/// The plugin calls in `LocalNotificationService` need a platform channel and
/// are verified on a device instead. The date arithmetic behind them is pure,
/// and it is where the real bugs live: hand `zonedSchedule` a slot that already
/// went by today and the notification fires immediately instead of on Sunday.
void main() {
  late tz.Location cairo;
  late tz.Location riyadh;

  setUpAll(() {
    tz_data.initializeTimeZones();
    // Cairo observes daylight saving; Riyadh never has. Both are used so a
    // helper that only works on a fixed-offset zone cannot pass.
    cairo = tz.getLocation('Africa/Cairo');
    riyadh = tz.getLocation('Asia/Riyadh');
  });

  group('nextWeeklyInstance', () {
    test('finds the coming weekday when it is still days away', () {
      // 2026-08-19 is a Wednesday.
      final tz.TZDateTime from = tz.TZDateTime(cairo, 2026, 8, 19, 8);

      final tz.TZDateTime next = nextWeeklyInstance(
        from,
        weekday: DateTime.sunday,
        hour: 9,
      );

      expect(next, tz.TZDateTime(cairo, 2026, 8, 23, 9));
    });

    test('uses today when the slot is still ahead of now', () {
      // 2026-08-23 is a Sunday, and 09:00 has not happened yet.
      final tz.TZDateTime from = tz.TZDateTime(cairo, 2026, 8, 23, 8, 59);

      final tz.TZDateTime next = nextWeeklyInstance(
        from,
        weekday: DateTime.sunday,
        hour: 9,
      );

      expect(next, tz.TZDateTime(cairo, 2026, 8, 23, 9));
    });

    test('skips a week when today is the right day but the hour has passed',
        () {
      final tz.TZDateTime from = tz.TZDateTime(cairo, 2026, 8, 23, 9, 30);

      final tz.TZDateTime next = nextWeeklyInstance(
        from,
        weekday: DateTime.sunday,
        hour: 9,
      );

      expect(next, tz.TZDateTime(cairo, 2026, 8, 30, 9));
    });

    test('treats the exact slot as already gone', () {
      // Strictly-after matters: scheduling for "now" is what makes a repeating
      // notification fire the moment it is registered.
      final tz.TZDateTime from = tz.TZDateTime(cairo, 2026, 8, 23, 9);

      final tz.TZDateTime next = nextWeeklyInstance(
        from,
        weekday: DateTime.sunday,
        hour: 9,
      );

      expect(next, tz.TZDateTime(cairo, 2026, 8, 30, 9));
    });

    test('crosses a year boundary', () {
      // 2026-12-31 is a Thursday, so the next Friday is in 2027.
      final tz.TZDateTime from = tz.TZDateTime(cairo, 2026, 12, 31, 23);

      final tz.TZDateTime next = nextWeeklyInstance(
        from,
        weekday: DateTime.friday,
        hour: 8,
      );

      expect(next, tz.TZDateTime(cairo, 2027, 1, 1, 8));
    });

    test('handles midnight, where naive day arithmetic breaks on DST days', () {
      final tz.TZDateTime from = tz.TZDateTime(cairo, 2026, 8, 19, 1);

      final tz.TZDateTime next = nextWeeklyInstance(
        from,
        weekday: DateTime.thursday,
        hour: 0,
      );

      expect(next, tz.TZDateTime(cairo, 2026, 8, 20));
      expect(next.hour, 0);
    });

    test('keeps the wall-clock hour and weekday on every day of a DST year',
        () {
      // Adding 24-hour Durations would slide the hour by one across Cairo's
      // spring-forward and autumn-back transitions. This is the guard.
      for (int day = 0; day < 400; day++) {
        final tz.TZDateTime from = tz.TZDateTime(
          cairo,
          2026,
          1,
          1,
          13,
        ).add(Duration(days: day));

        final tz.TZDateTime next = nextWeeklyInstance(
          from,
          weekday: DateTime.sunday,
          hour: 9,
        );

        expect(next.hour, 9, reason: 'day $day gave $next');
        expect(next.minute, 0, reason: 'day $day gave $next');
        expect(next.weekday, DateTime.sunday, reason: 'day $day gave $next');
        expect(next.isAfter(from), isTrue, reason: 'day $day gave $next');
        expect(
          next.difference(from).inDays,
          lessThanOrEqualTo(7),
          reason: 'day $day gave $next',
        );
      }
    });

    test('works in a zone without daylight saving', () {
      final tz.TZDateTime from = tz.TZDateTime(riyadh, 2026, 8, 19, 8);

      final tz.TZDateTime next = nextWeeklyInstance(
        from,
        weekday: DateTime.sunday,
        hour: 9,
      );

      expect(next, tz.TZDateTime(riyadh, 2026, 8, 23, 9));
      expect(next.location, riyadh);
    });

    test('clamps an out-of-range weekday instead of looping forever', () {
      final tz.TZDateTime from = tz.TZDateTime(cairo, 2026, 8, 19, 8);

      expect(
        nextWeeklyInstance(from, weekday: 0, hour: 9).weekday,
        DateTime.monday,
      );
      expect(
        nextWeeklyInstance(from, weekday: 99, hour: 9).weekday,
        DateTime.sunday,
      );
    });

    test('clamps an out-of-range hour', () {
      final tz.TZDateTime from = tz.TZDateTime(cairo, 2026, 8, 19, 8);

      expect(nextWeeklyInstance(from, weekday: 7, hour: -5).hour, 0);
      expect(nextWeeklyInstance(from, weekday: 7, hour: 99).hour, 23);
    });
  });

  group('nextMonthlyInstance', () {
    test('finds the first of next month', () {
      final tz.TZDateTime from = tz.TZDateTime(cairo, 2026, 8, 19, 8);

      final tz.TZDateTime next = nextMonthlyInstance(
        from,
        dayOfMonth: 1,
        hour: 10,
      );

      expect(next, tz.TZDateTime(cairo, 2026, 9, 1, 10));
    });

    test('uses today when the slot is still ahead of now', () {
      final tz.TZDateTime from = tz.TZDateTime(cairo, 2026, 8, 1, 9);

      final tz.TZDateTime next = nextMonthlyInstance(
        from,
        dayOfMonth: 1,
        hour: 10,
      );

      expect(next, tz.TZDateTime(cairo, 2026, 8, 1, 10));
    });

    test('treats the exact slot as already gone', () {
      final tz.TZDateTime from = tz.TZDateTime(cairo, 2026, 8, 1, 10);

      final tz.TZDateTime next = nextMonthlyInstance(
        from,
        dayOfMonth: 1,
        hour: 10,
      );

      expect(next, tz.TZDateTime(cairo, 2026, 9, 1, 10));
    });

    test('crosses a year boundary', () {
      final tz.TZDateTime from = tz.TZDateTime(cairo, 2026, 12, 15, 8);

      final tz.TZDateTime next = nextMonthlyInstance(
        from,
        dayOfMonth: 1,
        hour: 10,
      );

      expect(next, tz.TZDateTime(cairo, 2027, 1, 1, 10));
    });

    test('pulls day 31 back to the last day of a short month', () {
      // Rolling over into March instead would mean the user picked "the 31st"
      // and got the 3rd.
      final tz.TZDateTime from = tz.TZDateTime(cairo, 2026, 1, 31, 12);

      final tz.TZDateTime next = nextMonthlyInstance(
        from,
        dayOfMonth: 31,
        hour: 9,
      );

      expect(next, tz.TZDateTime(cairo, 2026, 2, 28, 9));
    });

    test('knows February has 29 days in a leap year', () {
      final tz.TZDateTime from = tz.TZDateTime(cairo, 2028, 1, 31, 12);

      final tz.TZDateTime next = nextMonthlyInstance(
        from,
        dayOfMonth: 31,
        hour: 9,
      );

      expect(next, tz.TZDateTime(cairo, 2028, 2, 29, 9));
    });

    test('clamps an out-of-range day of month', () {
      final tz.TZDateTime from = tz.TZDateTime(cairo, 2026, 8, 19, 8);

      expect(nextMonthlyInstance(from, dayOfMonth: 0, hour: 9).day, 1);
      expect(nextMonthlyInstance(from, dayOfMonth: 99, hour: 9).day, 31);
    });

    test('always lands after now, at the asked-for hour, every month', () {
      for (int month = 1; month <= 12; month++) {
        for (final int day in <int>[1, 15, 28]) {
          final tz.TZDateTime from = tz.TZDateTime(cairo, 2026, month, day, 13);

          final tz.TZDateTime next = nextMonthlyInstance(
            from,
            dayOfMonth: 1,
            hour: 10,
          );

          expect(next.day, 1, reason: '$from gave $next');
          expect(next.hour, 10, reason: '$from gave $next');
          expect(next.isAfter(from), isTrue, reason: '$from gave $next');
        }
      }
    });
  });

  group('resolveLocalLocation', () {
    test('matches a UTC DateTime by name', () {
      final tz.Location location = resolveLocalLocation(
        DateTime.utc(2026, 8, 19, 12),
      );

      expect(
        tz.TZDateTime.from(DateTime.utc(2026, 8, 19, 12), location).hour,
        12,
      );
    });

    test('returns a zone that agrees with the given offset', () {
      // Whatever machine runs this, the resolved zone must at least report the
      // same offset for that instant, or every scheduled alert is hours off.
      final DateTime now = DateTime(2026, 8, 19, 14, 30);

      final tz.Location location = resolveLocalLocation(now);

      expect(
        tz.TZDateTime.from(now, location).timeZoneOffset,
        now.timeZoneOffset,
      );
    });

    test('never returns null-ish nonsense for an arbitrary instant', () {
      for (final DateTime instant in <DateTime>[
        DateTime(2026),
        DateTime(2026, 7, 1),
        DateTime(1990, 3, 15),
      ]) {
        expect(resolveLocalLocation(instant).name, isNotEmpty);
      }
    });
  });
}
