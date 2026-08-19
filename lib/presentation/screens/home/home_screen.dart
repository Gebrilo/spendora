import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../application/providers/providers.dart';
import '../../../core/theme/colors.dart';
import '../../../core/theme/spacing.dart';
import '../../../core/theme/typography.dart';
import '../../../domain/value_objects/money.dart';
import '../../widgets/envelope_card.dart';
import '../../navigation/app_router.dart';
import '../../widgets/money_text.dart';

/// Home screen showing budget overview and envelope summary.
class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final totalAvailable = ref.watch(totalAvailableProvider);
    final totalSpent = ref.watch(totalSpentProvider);
    final envelopesAsync = ref.watch(currentEnvelopesProvider);
    final needsReviewAsync = ref.watch(needsReviewCountProvider);
    // `valueOrNull` rather than `when`: the only frame where preferences are
    // genuinely absent is a cold read with no startup preload, and a nameless
    // greeting is a better thing to show for that frame than an empty app bar.
    // `main()` installs `preloadedUserPreferencesOverride`, which resolves
    // synchronously, and Riverpod carries the previous value through the
    // `AsyncLoading` that follows an invalidation — so neither app start nor a
    // rename from Settings actually reaches that frame.
    final displayName =
        ref.watch(userPreferencesProvider).valueOrNull?.displayName;

    return Scaffold(
      body: CustomScrollView(
        slivers: [
          // App bar with greeting
          SliverAppBar(
            expandedHeight: 120,
            floating: false,
            pinned: true,
            flexibleSpace: FlexibleSpaceBar(
              title: Text(
                homeGreeting(now: DateTime.now(), displayName: displayName),
                style: theme.textTheme.titleLarge,
              ),
              titlePadding: const EdgeInsets.only(
                left: Spacing.screenPadding,
                bottom: Spacing.lg,
              ),
            ),
          ),

          // Budget summary card
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(Spacing.screenPadding),
              child: _BudgetSummaryCard(
                availableToSpend: totalAvailable,
                spentThisMonth: totalSpent,
              ),
            ),
          ),

          // Needs review banner
          needsReviewAsync.when(
            data: (count) {
              if (count == 0) return const SliverToBoxAdapter(child: SizedBox.shrink());
              return SliverToBoxAdapter(
                child: _NeedsReviewBanner(count: count),
              );
            },
            loading: () => const SliverToBoxAdapter(child: SizedBox.shrink()),
            error: (_, __) => const SliverToBoxAdapter(child: SizedBox.shrink()),
          ),

          // Envelopes section header
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                Spacing.screenPadding,
                Spacing.lg,
                Spacing.screenPadding,
                Spacing.sm,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Envelopes',
                    style: theme.textTheme.titleMedium,
                  ),
                  TextButton(
                    onPressed: () => context.go(AppRoutes.envelopes),
                    child: const Text('See all'),
                  ),
                ],
              ),
            ),
          ),

          // Envelope list
          envelopesAsync.when(
            data: (envelopes) {
              if (envelopes.isEmpty) {
                return const SliverToBoxAdapter(
                  child: _EmptyEnvelopesState(),
                );
              }
              return SliverList(
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    final envelope = envelopes[index];
                    return Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: Spacing.screenPadding,
                        vertical: Spacing.xs,
                      ),
                      child: EnvelopeCard(
                        envelope: envelope,
                        colorIndex: index,
                        onTap: () => context
                            .push('/envelopes/${envelope.id.value}'),
                      ),
                    );
                  },
                  childCount: envelopes.length > 6 ? 6 : envelopes.length,
                ),
              );
            },
            loading: () => const SliverToBoxAdapter(
              child: Center(
                child: Padding(
                  padding: EdgeInsets.all(Spacing.xxl),
                  child: CircularProgressIndicator(),
                ),
              ),
            ),
            error: (error, _) => SliverToBoxAdapter(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(Spacing.xxl),
                  child: Text('Error loading envelopes: $error'),
                ),
              ),
            ),
          ),

          // Bottom padding
          const SliverToBoxAdapter(
            child: SizedBox(height: 100),
          ),
        ],
      ),
    );
  }
}

/// Builds the home greeting, naming the user when they gave a name.
///
/// A top-level function taking [now] rather than a method reading the clock:
/// the time-of-day branches and the exact greeting strings are otherwise only
/// assertable by pumping the whole screen at the right hour of the day.
///
/// [displayName] arrives from `UserPreferences.displayName`, which
/// `PreferencesActions.setDisplayName` has already trimmed and reduced to null
/// when blank. It is deliberately not re-trimmed or re-tested for emptiness
/// here: that rule has one home, and copying it would let the two drift.
@visibleForTesting
String homeGreeting({required DateTime now, String? displayName}) {
  final String timeOfDay;
  if (now.hour < 12) {
    timeOfDay = 'Good morning';
  } else if (now.hour < 17) {
    timeOfDay = 'Good afternoon';
  } else {
    timeOfDay = 'Good evening';
  }

  if (displayName == null) return timeOfDay;
  return '$timeOfDay, $displayName';
}

class _BudgetSummaryCard extends StatelessWidget {
  /// Both fields were `dynamic`, which in a budgeting app is the worst place
  /// to lose type checking: `MoneyText` takes a `Money`, so a wrong type got
  /// past the compiler and failed at runtime on the screen the user opens
  /// first. `totalAvailableProvider` and `totalSpentProvider` are both
  /// `Provider<Money>`, so the annotation costs nothing and was only ever
  /// absent by omission.
  final Money availableToSpend;

  /// See [availableToSpend].
  final Money spentThisMonth;

  const _BudgetSummaryCard({
    required this.availableToSpend,
    required this.spentThisMonth,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Container(
      padding: const EdgeInsets.all(Spacing.xl),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            AppColors.primary,
            AppColors.primaryDark,
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: AppColors.primary.withOpacity(0.3),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Available to spend',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: Colors.white.withOpacity(0.8),
            ),
          ),
          const SizedBox(height: Spacing.xs),
          MoneyText(
            money: availableToSpend,
            style: MoneyTypography.displayLarge.copyWith(
              color: Colors.white,
            ),
          ),
          const SizedBox(height: Spacing.xl),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Spent this month',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: Colors.white.withOpacity(0.7),
                      ),
                    ),
                    const SizedBox(height: Spacing.xs),
                    MoneyText(
                      money: spentThisMonth,
                      style: MoneyTypography.displaySmall.copyWith(
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _NeedsReviewBanner extends StatelessWidget {
  final int count;

  const _NeedsReviewBanner({required this.count});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Spacing.screenPadding),
      child: InkWell(
        onTap: () => context.push(AppRoutes.reviewInbox),
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.all(Spacing.md),
          decoration: BoxDecoration(
            color: AppColors.warningLight,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.warning.withOpacity(0.3)),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.warning,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(
                  Icons.pending_actions,
                  color: Colors.white,
                  size: 20,
                ),
              ),
              const SizedBox(width: Spacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Needs Review',
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: AppColors.warningDark,
                      ),
                    ),
                    Text(
                      '$count transaction${count > 1 ? 's' : ''} waiting',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: AppColors.warningDark.withOpacity(0.8),
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right,
                color: AppColors.warningDark,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyEnvelopesState extends StatelessWidget {
  const _EmptyEnvelopesState();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.all(Spacing.xxl),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.account_balance_wallet_outlined,
            size: 64,
            color: theme.colorScheme.outline,
          ),
          const SizedBox(height: Spacing.lg),
          Text(
            'No envelopes yet',
            style: theme.textTheme.titleMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: Spacing.sm),
          Text(
            'Create your first envelope to start budgeting',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.outline,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: Spacing.xl),
          ElevatedButton.icon(
            onPressed: () => context.push(AppRoutes.envelopeCreate),
            icon: const Icon(Icons.add),
            label: const Text('Create Envelope'),
          ),
        ],
      ),
    );
  }
}
