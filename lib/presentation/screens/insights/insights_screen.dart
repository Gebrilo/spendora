import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../application/providers/insights_providers.dart';
import '../../../application/services/insights/insights_service.dart';
import '../../../core/theme/spacing.dart';
import '../../widgets/money_text.dart';

/// Insights and analytics screen.
class InsightsScreen extends ConsumerWidget {
  const InsightsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selectedPeriod = ref.watch(selectedInsightsPeriodProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Insights'),
        actions: [
          PopupMenuButton<InsightsPeriod>(
            icon: const Icon(Icons.calendar_today),
            tooltip: 'Select period',
            onSelected: (period) {
              ref.read(selectedInsightsPeriodProvider.notifier).state = period;
            },
            itemBuilder: (context) => [
              _buildPeriodMenuItem(InsightsPeriod.thisMonth, 'This Month', selectedPeriod),
              _buildPeriodMenuItem(InsightsPeriod.lastMonth, 'Last Month', selectedPeriod),
              _buildPeriodMenuItem(InsightsPeriod.last3Months, 'Last 3 Months', selectedPeriod),
              _buildPeriodMenuItem(InsightsPeriod.last6Months, 'Last 6 Months', selectedPeriod),
              _buildPeriodMenuItem(InsightsPeriod.thisYear, 'This Year', selectedPeriod),
            ],
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(periodSummaryProvider);
          ref.invalidate(topMerchantsProvider);
          ref.invalidate(monthlyTrendProvider);
        },
        child: ListView(
          padding: const EdgeInsets.all(Spacing.screenPadding),
          children: [
            _PeriodHeader(),
            const SizedBox(height: Spacing.lg),
            _SpendingSummaryCard(),
            const SizedBox(height: Spacing.lg),
            _CashFlowCard(),
            const SizedBox(height: Spacing.lg),
            _TopMerchantsCard(),
            const SizedBox(height: Spacing.lg),
            _MonthlyTrendCard(),
            const SizedBox(height: 100),
          ],
        ),
      ),
    );
  }

  PopupMenuItem<InsightsPeriod> _buildPeriodMenuItem(
    InsightsPeriod period,
    String label,
    InsightsPeriod selected,
  ) {
    return PopupMenuItem<InsightsPeriod>(
      value: period,
      child: Row(
        children: [
          if (period == selected)
            const Icon(Icons.check, size: 18)
          else
            const SizedBox(width: 18),
          const SizedBox(width: 8),
          Text(label),
        ],
      ),
    );
  }
}

class _PeriodHeader extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final dateRange = ref.watch(insightsDateRangeProvider);
    final period = ref.watch(selectedInsightsPeriodProvider);

    String periodLabel;
    switch (period) {
      case InsightsPeriod.thisMonth:
        periodLabel = 'This Month';
        break;
      case InsightsPeriod.lastMonth:
        periodLabel = 'Last Month';
        break;
      case InsightsPeriod.last3Months:
        periodLabel = 'Last 3 Months';
        break;
      case InsightsPeriod.last6Months:
        periodLabel = 'Last 6 Months';
        break;
      case InsightsPeriod.thisYear:
        periodLabel = 'This Year';
        break;
      case InsightsPeriod.custom:
        periodLabel = 'Custom Range';
        break;
    }

    return Row(
      children: [
        Icon(
          Icons.date_range,
          size: 16,
          color: theme.colorScheme.primary,
        ),
        const SizedBox(width: Spacing.sm),
        Text(
          periodLabel,
          style: theme.textTheme.titleSmall?.copyWith(
            color: theme.colorScheme.primary,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(width: Spacing.sm),
        Text(
          '(${dateRange.formatted})',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _SpendingSummaryCard extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final summaryAsync = ref.watch(periodSummaryProvider);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(Spacing.md),
        child: summaryAsync.when(
          loading: () => const Center(
            child: Padding(
              padding: EdgeInsets.all(Spacing.lg),
              child: CircularProgressIndicator(),
            ),
          ),
          error: (e, _) => Center(
            child: Text(
              'Could not load summary',
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
          data: (summary) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Summary',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: Spacing.md),
              Row(
                children: [
                  Expanded(
                    child: _SummaryItem(
                      label: 'Income',
                      amount: summary.totalIncome,
                      color: theme.colorScheme.primary,
                      icon: Icons.arrow_downward,
                    ),
                  ),
                  Expanded(
                    child: _SummaryItem(
                      label: 'Expenses',
                      amount: summary.totalExpenses,
                      color: theme.colorScheme.error,
                      icon: Icons.arrow_upward,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: Spacing.md),
              const Divider(),
              const SizedBox(height: Spacing.sm),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Transactions',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  Text(
                    '${summary.transactionCount}',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SummaryItem extends StatelessWidget {
  final String label;
  final dynamic amount;
  final Color color;
  final IconData icon;

  const _SummaryItem({
    required this.label,
    required this.amount,
    required this.color,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 4),
            Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        MoneyText(
          money: amount,
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w600,
            color: color,
          ),
        ),
      ],
    );
  }
}

class _CashFlowCard extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final summaryAsync = ref.watch(periodSummaryProvider);

    return summaryAsync.when(
      loading: () => const SizedBox.shrink(),
      error: (_, __) => const SizedBox.shrink(),
      data: (summary) {
        final isPositive = !summary.isOverspending;

        return Card(
          color: isPositive
              ? theme.colorScheme.primaryContainer
              : theme.colorScheme.errorContainer,
          child: Padding(
            padding: const EdgeInsets.all(Spacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      isPositive ? Icons.trending_up : Icons.trending_down,
                      color: isPositive
                          ? theme.colorScheme.onPrimaryContainer
                          : theme.colorScheme.onErrorContainer,
                    ),
                    const SizedBox(width: Spacing.sm),
                    Text(
                      'Net Cash Flow',
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: isPositive
                            ? theme.colorScheme.onPrimaryContainer
                            : theme.colorScheme.onErrorContainer,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: Spacing.sm),
                MoneyText(
                  money: summary.netCashFlow,
                  showSign: true,
                  style: theme.textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: isPositive
                        ? theme.colorScheme.onPrimaryContainer
                        : theme.colorScheme.onErrorContainer,
                  ),
                ),
                const SizedBox(height: Spacing.sm),
                Text(
                  isPositive
                      ? 'You saved ${summary.formattedSavingsRate} of your income'
                      : 'You spent more than you earned this period',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: isPositive
                        ? theme.colorScheme.onPrimaryContainer.withOpacity(0.8)
                        : theme.colorScheme.onErrorContainer.withOpacity(0.8),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _TopMerchantsCard extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final merchantsAsync = ref.watch(topMerchantsProvider);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(Spacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Top Merchants',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: Spacing.md),
            merchantsAsync.when(
              loading: () => const Center(
                child: Padding(
                  padding: EdgeInsets.all(Spacing.lg),
                  child: CircularProgressIndicator(),
                ),
              ),
              error: (e, _) => Center(
                child: Padding(
                  padding: const EdgeInsets.all(Spacing.lg),
                  child: Text(
                    'Could not load merchants',
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
              ),
              data: (merchants) {
                if (merchants.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.all(Spacing.lg),
                    child: Center(
                      child: Column(
                        children: [
                          Icon(
                            Icons.store_outlined,
                            size: 48,
                            color: theme.colorScheme.outline,
                          ),
                          const SizedBox(height: Spacing.sm),
                          Text(
                            'No transactions yet',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }

                return Column(
                  children: merchants.asMap().entries.map((entry) {
                    final index = entry.key;
                    final merchant = entry.value;
                    return _MerchantRow(
                      rank: index + 1,
                      merchant: merchant,
                    );
                  }).toList(),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _MerchantRow extends StatelessWidget {
  final int rank;
  final MerchantSpending merchant;

  const _MerchantRow({
    required this.rank,
    required this.merchant,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Spacing.sm),
      child: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(6),
            ),
            alignment: Alignment.center,
            child: Text(
              '$rank',
              style: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w600,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: Spacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  merchant.merchantName,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  '${merchant.transactionCount} transaction${merchant.transactionCount > 1 ? 's' : ''}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          MoneyText(
            money: merchant.totalAmount,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _MonthlyTrendCard extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final trendAsync = ref.watch(monthlyTrendProvider);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(Spacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Monthly Trend',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: Spacing.md),
            trendAsync.when(
              loading: () => const Center(
                child: Padding(
                  padding: EdgeInsets.all(Spacing.lg),
                  child: CircularProgressIndicator(),
                ),
              ),
              error: (e, _) => Center(
                child: Padding(
                  padding: const EdgeInsets.all(Spacing.lg),
                  child: Text(
                    'Could not load trend',
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
              ),
              data: (trends) {
                if (trends.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.all(Spacing.lg),
                    child: Center(
                      child: Text(
                        'Not enough data',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  );
                }

                // Find max for scaling
                var maxValue = 0;
                for (final t in trends) {
                  if (t.income.minorUnits > maxValue) {
                    maxValue = t.income.minorUnits;
                  }
                  if (t.expenses.minorUnits > maxValue) {
                    maxValue = t.expenses.minorUnits;
                  }
                }

                return Column(
                  children: [
                    // Legend
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        _LegendItem(
                          color: theme.colorScheme.primary,
                          label: 'Income',
                        ),
                        const SizedBox(width: Spacing.lg),
                        _LegendItem(
                          color: theme.colorScheme.error,
                          label: 'Expenses',
                        ),
                      ],
                    ),
                    const SizedBox(height: Spacing.md),
                    // Chart
                    SizedBox(
                      height: 150,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: trends.map((trend) {
                          return Expanded(
                            child: _TrendBar(
                              trend: trend,
                              maxValue: maxValue,
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _LegendItem extends StatelessWidget {
  final Color color;
  final String label;

  const _LegendItem({required this.color, required this.label});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 12,
          height: 12,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 4),
        Text(
          label,
          style: theme.textTheme.bodySmall,
        ),
      ],
    );
  }
}

class _TrendBar extends StatelessWidget {
  final MonthlyTrend trend;
  final int maxValue;

  const _TrendBar({required this.trend, required this.maxValue});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    final incomeHeight = maxValue > 0
        ? (trend.income.minorUnits / maxValue * 100).clamp(0.0, 100.0)
        : 0.0;
    final expenseHeight = maxValue > 0
        ? (trend.expenses.minorUnits / maxValue * 100).clamp(0.0, 100.0)
        : 0.0;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: FractionallySizedBox(
                    heightFactor: incomeHeight / 100,
                    child: Container(
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primary,
                        borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(4),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 2),
                Expanded(
                  child: FractionallySizedBox(
                    heightFactor: expenseHeight / 100,
                    child: Container(
                      decoration: BoxDecoration(
                        color: theme.colorScheme.error,
                        borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(4),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Text(
            trend.monthName,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
