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
    final startDate = DateTime(year, month, firstDayOfMonth);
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

  /// Creates the current month's budget period.
  factory BudgetPeriod.current({int firstDayOfMonth = 1}) {
    final now = DateTime.now();
    return BudgetPeriod.forMonth(
      year: now.year,
      month: now.month,
      firstDayOfMonth: firstDayOfMonth,
      isCurrent: true,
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

  static DateTime _calculateEndDate(int year, int month, int firstDayOfMonth) {
    // End date is the day before next period starts
    DateTime nextPeriodStart;
    if (month == 12) {
      nextPeriodStart = DateTime(year + 1, 1, firstDayOfMonth);
    } else {
      nextPeriodStart = DateTime(year, month + 1, firstDayOfMonth);
    }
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
