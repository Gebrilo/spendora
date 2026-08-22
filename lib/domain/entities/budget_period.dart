import 'package:equatable/equatable.dart';
import '../value_objects/value_objects.dart';

/// Represents a budget period (typically monthly).
///
/// Budget periods contain envelope allocations and track
/// historical spending. They allow the app to maintain
/// accurate historical records even when allocations change.
class BudgetPeriod extends Equatable {
  /// Unique identifier
  final BudgetPeriodId id;

  /// Start date of the period (inclusive)
  final DateTime startDate;

  /// End date of the period (inclusive)
  final DateTime endDate;

  /// Display name (e.g., "August 2026")
  final String name;

  /// Whether this is the current active period
  final bool isCurrent;

  /// When the period was created
  final DateTime createdAt;

  const BudgetPeriod({
    required this.id,
    required this.startDate,
    required this.endDate,
    required this.name,
    required this.isCurrent,
    required this.createdAt,
  });

  /// Creates a budget period for a specific month.
  factory BudgetPeriod.forMonth({
    required int year,
    required int month,
    int firstDayOfMonth = 1,
    bool isCurrent = false,
  }) {
    final startDate = DateTime(year, month, _clampDay(year, month, firstDayOfMonth));
    final endDate = _calculateEndDate(year, month, firstDayOfMonth);
    final name = _formatMonthName(year, month);

    return BudgetPeriod(
      id: BudgetPeriodId.generate(),
      startDate: startDate,
      endDate: endDate,
      name: name,
      isCurrent: isCurrent,
      createdAt: DateTime.now(),
    );
  }

  /// Creates the budget period that contains [date].
  ///
  /// This is the factory to use whenever the question is "which period does
  /// this date belong to", which is almost always the question. [forMonth] names
  /// a period by the calendar month its start falls in, and those are the same
  /// thing only when [firstDayOfMonth] is 1.
  ///
  /// With a cycle starting on the 26th, the period containing the 22nd of August
  /// began on the 26th of *July*. Asking [forMonth] for August would return a
  /// period starting on the 26th of August - one that has not begun yet - which
  /// is how a salary-day budget ends up empty for the first three weeks of every
  /// cycle.
  ///
  /// A [firstDayOfMonth] later than a month is long is clamped to that month's
  /// last day, so a cycle starting on the 31st runs from the 28th in February
  /// rather than silently rolling into March.
  factory BudgetPeriod.containing(
    DateTime date, {
    int firstDayOfMonth = 1,
    bool isCurrent = false,
  }) {
    final day = _clampDay(date.year, date.month, firstDayOfMonth);
    // Before this month's cycle day, the period began in the previous month.
    final startsThisMonth = date.day >= day;
    final anchor = startsThisMonth
        ? DateTime(date.year, date.month)
        : DateTime(date.year, date.month - 1);

    return BudgetPeriod.forMonth(
      year: anchor.year,
      month: anchor.month,
      firstDayOfMonth: firstDayOfMonth,
      isCurrent: isCurrent,
    );
  }

  /// Creates the budget period containing today.
  factory BudgetPeriod.current({int firstDayOfMonth = 1}) {
    return BudgetPeriod.containing(
      DateTime.now(),
      firstDayOfMonth: firstDayOfMonth,
      isCurrent: true,
    );
  }

  /// The period that follows this one, on the same cycle day.
  ///
  /// Derived from [startDate] rather than from [endDate] + 1 day, so the cycle
  /// day survives a short month: a cycle on the 31st runs to the 28th of
  /// February, and the period after it must return to the 31st of March rather
  /// than inheriting the 1st from where February happened to end.
  BudgetPeriod next({int firstDayOfMonth = 1, bool isCurrent = false}) {
    final anchor = DateTime(startDate.year, startDate.month + 1);
    return BudgetPeriod.forMonth(
      year: anchor.year,
      month: anchor.month,
      firstDayOfMonth: firstDayOfMonth,
      isCurrent: isCurrent,
    );
  }

  /// Number of days in this period.
  int get totalDays => endDate.difference(startDate).inDays + 1;

  /// Days elapsed since start of period.
  int get daysElapsed {
    final now = DateTime.now();
    if (now.isBefore(startDate)) return 0;
    if (now.isAfter(endDate)) return totalDays;
    return now.difference(startDate).inDays + 1;
  }

  /// Days remaining in this period.
  int get daysRemaining => totalDays - daysElapsed;

  /// Progress through the period (0.0 to 1.0).
  double get progress => daysElapsed / totalDays;

  /// Whether a date falls within this period.
  bool containsDate(DateTime date) {
    final dateOnly = DateTime(date.year, date.month, date.day);
    return !dateOnly.isBefore(startDate) && !dateOnly.isAfter(endDate);
  }

  /// Creates a copy with updated fields.
  BudgetPeriod copyWith({
    DateTime? startDate,
    DateTime? endDate,
    String? name,
    bool? isCurrent,
  }) {
    return BudgetPeriod(
      id: id,
      startDate: startDate ?? this.startDate,
      endDate: endDate ?? this.endDate,
      name: name ?? this.name,
      isCurrent: isCurrent ?? this.isCurrent,
      createdAt: createdAt,
    );
  }

  /// The cycle day, clamped to the length of the given month.
  ///
  /// A cycle day of 29, 30 or 31 does not exist in every month. Passing it
  /// straight to DateTime would roll the date into the following month - the 31st
  /// of February becoming the 3rd of March - which would silently shorten one
  /// period and lengthen the next.
  static int _clampDay(int year, int month, int firstDayOfMonth) {
    final daysInMonth = DateTime(year, month + 1, 0).day;
    return firstDayOfMonth.clamp(1, daysInMonth);
  }

  static DateTime _calculateEndDate(int year, int month, int firstDayOfMonth) {
    // End date is the day before the next period starts, with the cycle day
    // clamped in the *next* month rather than this one: a period starting on the
    // 31st of January ends on the 27th of February, the day before a cycle day
    // clamped to the 28th.
    final nextMonth = DateTime(year, month + 1);
    final nextDay = _clampDay(nextMonth.year, nextMonth.month, firstDayOfMonth);
    final nextPeriodStart = DateTime(nextMonth.year, nextMonth.month, nextDay);
    return nextPeriodStart.subtract(const Duration(days: 1));
  }

  static String _formatMonthName(int year, int month) {
    const months = [
      'January', 'February', 'March', 'April', 'May', 'June',
      'July', 'August', 'September', 'October', 'November', 'December'
    ];
    return '${months[month - 1]} $year';
  }

  @override
  List<Object?> get props => [id, startDate, endDate, name, isCurrent, createdAt];
}
