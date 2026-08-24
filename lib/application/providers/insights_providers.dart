import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/insights/insights_service.dart';
import 'preferences_providers.dart';
import 'repository_providers.dart';

/// Provider for the insights service.
final insightsServiceProvider = Provider<InsightsService>((ref) {
  final transactionRepo = ref.watch(transactionRepositoryProvider);
  final envelopeRepo = ref.watch(envelopeRepositoryProvider);

  return InsightsService(
    transactionRepository: transactionRepo,
    envelopeRepository: envelopeRepo,
    // Read only for each account's opening-balance date, so a backfill scan
    // cannot report spending the user's typed opening balance already covers.
    accountRepository: ref.watch(accountRepositoryProvider),
  );
});

/// Provider for the current month date range.
final currentMonthRangeProvider = Provider<DateRange>((ref) {
  final now = DateTime.now();
  final startOfMonth = DateTime(now.year, now.month, 1);
  final endOfMonth = DateTime(now.year, now.month + 1, 0, 23, 59, 59);
  return DateRange(start: startOfMonth, end: endOfMonth);
});

/// Provider for spending summary of the current month.
final currentMonthSummaryProvider = FutureProvider<SpendingSummary>((ref) async {
  final service = ref.watch(insightsServiceProvider);
  final dateRange = ref.watch(currentMonthRangeProvider);

  return service.getSpendingSummary(
    startDate: dateRange.start,
    endDate: dateRange.end,
  );
});

/// Provider for top merchants of the current month.
final topMerchantsProvider = FutureProvider<List<MerchantSpending>>((ref) async {
  final service = ref.watch(insightsServiceProvider);
  final dateRange = ref.watch(currentMonthRangeProvider);

  return service.getTopMerchants(
    startDate: dateRange.start,
    endDate: dateRange.end,
    limit: 5,
  );
});

/// Provider for monthly trend (last 6 months).
final monthlyTrendProvider = FutureProvider<List<MonthlyTrend>>((ref) async {
  final service = ref.watch(insightsServiceProvider);
  // On the user's own cycle, so these totals agree with the envelope totals on
  // the budget screen. Calendar months would put a salary arriving on the 26th
  // in a different bucket from the envelopes it funds.
  final preferences = await ref.watch(userPreferencesProvider.future);
  return service.getMonthlyTrend(
    monthsBack: 6,
    firstDayOfMonth: preferences.firstDayOfBudgetMonth,
  );
});

/// State for selected time period in insights.
enum InsightsPeriod {
  thisMonth,
  lastMonth,
  last3Months,
  last6Months,
  thisYear,
  custom,
}

/// Provider for the currently selected insights period.
final selectedInsightsPeriodProvider = StateProvider<InsightsPeriod>((ref) {
  return InsightsPeriod.thisMonth;
});

/// Provider for the date range based on selected period.
final insightsDateRangeProvider = Provider<DateRange>((ref) {
  final period = ref.watch(selectedInsightsPeriodProvider);
  final now = DateTime.now();

  switch (period) {
    case InsightsPeriod.thisMonth:
      return DateRange(
        start: DateTime(now.year, now.month, 1),
        end: DateTime(now.year, now.month + 1, 0, 23, 59, 59),
      );
    case InsightsPeriod.lastMonth:
      return DateRange(
        start: DateTime(now.year, now.month - 1, 1),
        end: DateTime(now.year, now.month, 0, 23, 59, 59),
      );
    case InsightsPeriod.last3Months:
      return DateRange(
        start: DateTime(now.year, now.month - 2, 1),
        end: DateTime(now.year, now.month + 1, 0, 23, 59, 59),
      );
    case InsightsPeriod.last6Months:
      return DateRange(
        start: DateTime(now.year, now.month - 5, 1),
        end: DateTime(now.year, now.month + 1, 0, 23, 59, 59),
      );
    case InsightsPeriod.thisYear:
      return DateRange(
        start: DateTime(now.year, 1, 1),
        end: DateTime(now.year, 12, 31, 23, 59, 59),
      );
    case InsightsPeriod.custom:
      // For custom, use this month as default
      return DateRange(
        start: DateTime(now.year, now.month, 1),
        end: DateTime(now.year, now.month + 1, 0, 23, 59, 59),
      );
  }
});

/// Provider for spending summary based on selected period.
final periodSummaryProvider = FutureProvider<SpendingSummary>((ref) async {
  final service = ref.watch(insightsServiceProvider);
  final dateRange = ref.watch(insightsDateRangeProvider);

  return service.getSpendingSummary(
    startDate: dateRange.start,
    endDate: dateRange.end,
  );
});

/// Simple date range class.
class DateRange {
  final DateTime start;
  final DateTime end;

  const DateRange({required this.start, required this.end});

  /// Number of days in the range.
  int get dayCount => end.difference(start).inDays + 1;

  /// Formatted range string.
  String get formatted {
    final startStr = '${start.day}/${start.month}';
    final endStr = '${end.day}/${end.month}';
    if (start.year != end.year) {
      return '${start.day}/${start.month}/${start.year} - ${end.day}/${end.month}/${end.year}';
    }
    return '$startStr - $endStr';
  }
}
