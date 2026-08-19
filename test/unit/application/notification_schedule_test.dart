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

    // Hour 0 is the case that matters and the case the first version of this
    // test missed: Egypt moves its clocks at midnight, so on the spring-forward
    // date 00:00 is a wall-clock time that does not exist. An hour-9 loop never
    // touches the gap and therefore proved nothing about it.
    // Cairo moves its clocks at midnight on the last Friday of April, so
    // 2026-04-24 00:00 and 2027-04-30 00:00 are wall-clock times that do not
    // exist. Friday is therefore the weekday that exercises the gap, and hour 0
    // the hour: the first version of this test looped over Sunday at hour 9 and
    // so proved nothing about either.
    for (final int targetWeekday in <int>[DateTime.friday, DateTime.sunday]) {
      for (final int targetHour in <int>[0, 1, 9, 23]) {
        test(
          'keeps wall-clock hour $targetHour on weekday $targetWeekday across '
          'two DST years', () {
            for (int day = 0; day < 760; day++) {
              final tz.TZDateTime from = tz.TZDateTime(
                cairo,
                2026,
                1,
                1,
                13,
              ).add(Duration(days: day));

              final tz.TZDateTime next = nextWeeklyInstance(
                from,
                weekday: targetWeekday,
                hour: targetHour,
              );

              expect(next.hour, targetHour, reason: 'day $day gave $next');
              expect(next.minute, 0, reason: 'day $day gave $next');
              expect(next.weekday, targetWeekday, reason: 'day $day gave $next');
              expect(next.isAfter(from), isTrue, reason: 'day $day gave $next');
              // 14, not 7: a slot inside the spring-forward gap is deliberately
              // passed over to the week after it.
              expect(
                next.difference(from).inDays,
                lessThanOrEqualTo(14),
                reason: 'day $day gave $next',
              );
            }
          },
        );
      }
    }

    test('skips the Friday midnight that daylight saving deletes', () {
      // Absorbing the gap would return 2026-04-24 01:00, and because Android
      // reads the hour off the anchor date it was handed, that 01:00 would then
      // repeat every week forever. Skipping to the next Friday costs one
      // delivery, once a year, and keeps the recurrence on midnight.
      final tz.TZDateTime from = tz.TZDateTime(cairo, 2026, 4, 17, 13);

      final tz.TZDateTime next = nextWeeklyInstance(
        from,
        weekday: DateTime.friday,
        hour: 0,
      );

      expect(next, tz.TZDateTime(cairo, 2026, 5, 1));
      expect(next.hour, 0);
    });

    test('does not skip the Friday one hour past the gap', () {
      // 01:00 exists on that date -- it is what midnight became -- so the
      // skip must not be triggered by proximity to a transition.
      final tz.TZDateTime from = tz.TZDateTime(cairo, 2026, 4, 17, 13);

      final tz.TZDateTime next = nextWeeklyInstance(
        from,
        weekday: DateTime.friday,
        hour: 1,
      );

      expect(next, tz.TZDateTime(cairo, 2026, 4, 24, 1));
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
      // and got the 3rd. Note this governs only the *first* delivery: Android's
      // repeat loop matches the day-of-month of whatever anchor it was handed,
      // so an anchor of 28 February goes on firing on the 28th, and an anchor of
      // the 31st walks straight past February. See nextMonthlyInstance.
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

    test('skips the month whose chosen midnight daylight saving deletes', () {
      // Day 24 at hour 0 lands exactly on Cairo's 2026 transition. Absorbing it
      // would anchor the recurrence at 01:00 for good; skipping to May costs one
      // month and keeps it at midnight. This is the price of the guarantee, and
      // it is worth stating: a monthly gap costs a month, not a week.
      final tz.TZDateTime from = tz.TZDateTime(cairo, 2026, 3, 24, 13);

      final tz.TZDateTime next = nextMonthlyInstance(
        from,
        dayOfMonth: 24,
        hour: 0,
      );

      expect(next, tz.TZDateTime(cairo, 2026, 5, 24));
      expect(next.hour, 0);
    });

    test('keeps the chosen midnight for every start date around the gap', () {
      for (int day = 1; day <= 31; day++) {
        final tz.TZDateTime from = tz.TZDateTime(cairo, 2026, 3, day, 13);

        final tz.TZDateTime next = nextMonthlyInstance(
          from,
          dayOfMonth: 24,
          hour: 0,
        );

        expect(next.hour, 0, reason: 'from $from gave $next');
        expect(next.day, 24, reason: 'from $from gave $next');
        expect(next.isAfter(from), isTrue, reason: 'from $from gave $next');
      }
    });

    test('every hour and every day of the month survives two years', () {
      for (int hour = 0; hour < 24; hour++) {
        for (int month = 1; month <= 12; month++) {
          for (final int dayOfMonth in <int>[1, 24, 28]) {
            for (final int year in <int>[2026, 2027]) {
              final tz.TZDateTime from = tz.TZDateTime(
                cairo,
                year,
                month,
                10,
                13,
              );

              final tz.TZDateTime next = nextMonthlyInstance(
                from,
                dayOfMonth: dayOfMonth,
                hour: hour,
              );

              expect(
                next.hour,
                hour,
                reason: '$year-$month day $dayOfMonth hour $hour gave $next',
              );
              expect(
                next.day,
                dayOfMonth,
                reason: '$year-$month day $dayOfMonth hour $hour gave $next',
              );
            }
          }
        }
      }
    });
  });

  group('resolveLocalLocation', () {
    test('resolves a UTC DateTime to a zone that is UTC all year', () {
      // Not a step-1 name match, despite how it reads: the database has no
      // 'UTC' key (tz.UTC.name is 'Etc/UTC'), so resolution actually happens on
      // the abbreviation. Asserting only the offset at one instant would also be
      // satisfied by any zone that happens to sit at +00:00 today, hence the
      // check six months apart, across where a European DST rule would bite.
      final DateTime instant = DateTime.utc(2026, 8, 19, 12);

      final tz.Location location = resolveLocalLocation(instant);

      expect(tz.TZDateTime.from(instant, location).timeZoneOffset, Duration.zero);
      expect(
        tz.TZDateTime.from(
          DateTime.utc(2026, 1, 19, 12),
          location,
        ).timeZoneOffset,
        Duration.zero,
      );
      expect(tz.TZDateTime.from(instant, location).hour, 12);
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
