import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/domain/entities/budget_period.dart';

void main() {
  group('BudgetPeriod.containing', () {
    test('a calendar cycle is unchanged', () {
      final period = BudgetPeriod.containing(DateTime(2026, 8, 22));

      expect(period.startDate, DateTime(2026, 8, 1));
      expect(period.endDate, DateTime(2026, 8, 31));
    });

    test('before the cycle day, the period began last month', () {
      // The case a salary-day budget lives or dies on: paid on the 26th, so on
      // the 22nd of August the money being spent arrived on the 26th of July.
      final period = BudgetPeriod.containing(
        DateTime(2026, 8, 22),
        firstDayOfMonth: 26,
      );

      expect(period.startDate, DateTime(2026, 7, 26));
      expect(period.endDate, DateTime(2026, 8, 25));
    });

    test('on the cycle day, a new period starts', () {
      final period = BudgetPeriod.containing(
        DateTime(2026, 8, 26),
        firstDayOfMonth: 26,
      );

      expect(period.startDate, DateTime(2026, 8, 26));
      expect(period.endDate, DateTime(2026, 9, 25));
    });

    test('the day before the cycle day closes the old period', () {
      final period = BudgetPeriod.containing(
        DateTime(2026, 8, 25),
        firstDayOfMonth: 26,
      );

      expect(period.startDate, DateTime(2026, 7, 26));
      expect(period.endDate, DateTime(2026, 8, 25));
      expect(period.containsDate(DateTime(2026, 8, 25)), isTrue);
      expect(period.containsDate(DateTime(2026, 8, 26)), isFalse);
    });

    test('a period spanning the new year is contiguous', () {
      final december = BudgetPeriod.containing(
        DateTime(2026, 12, 30),
        firstDayOfMonth: 26,
      );

      expect(december.startDate, DateTime(2026, 12, 26));
      expect(december.endDate, DateTime(2027, 1, 25));

      final january = BudgetPeriod.containing(
        DateTime(2027, 1, 5),
        firstDayOfMonth: 26,
      );
      expect(january.startDate, DateTime(2026, 12, 26));
    });

    test('a cycle day longer than the month is clamped, not rolled over', () {
      // The 31st does not exist in February. Passing it to DateTime unclamped
      // would produce the 3rd of March and silently move the boundary.
      final february = BudgetPeriod.containing(
        DateTime(2026, 2, 10),
        firstDayOfMonth: 31,
      );

      expect(february.startDate, DateTime(2026, 1, 31));
      expect(february.endDate, DateTime(2026, 2, 27));

      final march = BudgetPeriod.containing(
        DateTime(2026, 3, 1),
        firstDayOfMonth: 31,
      );
      // February's period ended on the 27th, so March's begins on the 28th and
      // runs to the day before the 31st.
      expect(march.startDate, DateTime(2026, 2, 28));
      expect(march.endDate, DateTime(2026, 3, 30));
    });

    test('consecutive periods never overlap and never leave a gap', () {
      for (final cycleDay in [1, 15, 26, 29, 31]) {
        var period = BudgetPeriod.containing(
          DateTime(2026, 1, 1),
          firstDayOfMonth: cycleDay,
        );

        for (var i = 0; i < 24; i++) {
          final next = period.next(firstDayOfMonth: cycleDay);
          expect(
            next.startDate,
            period.endDate.add(const Duration(days: 1)),
            reason: 'cycle day $cycleDay, period $i: '
                '${period.startDate}..${period.endDate} then ${next.startDate}',
          );
          expect(next.endDate.isAfter(next.startDate), isTrue,
              reason: 'cycle day $cycleDay, period $i');
          period = next;
        }
      }
    });

    test('next returns to the cycle day after a short month', () {
      // January's period is clamped by February's length; the period after it
      // must return to the 31st rather than inheriting the clamp.
      final january = BudgetPeriod.containing(
        DateTime(2026, 1, 31),
        firstDayOfMonth: 31,
      );
      expect(january.startDate, DateTime(2026, 1, 31));

      final february = january.next(firstDayOfMonth: 31);
      expect(february.startDate, DateTime(2026, 2, 28));

      final march = february.next(firstDayOfMonth: 31);
      expect(march.startDate, DateTime(2026, 3, 31));
    });
  });
}
