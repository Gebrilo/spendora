import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../application/providers/providers.dart';
import '../../../core/theme/colors.dart';
import '../../../core/theme/spacing.dart';
import '../../../core/theme/typography.dart';
import '../../../domain/entities/account.dart';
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
    // The whole ordered list, not just the default one: index 0 *is* the
    // default (see `defaultAccountProvider`), and the rest are what the pager
    // swipes to. Reading the list once keeps the card the user lands on and the
    // pages behind it from being answered by two separate futures.
    final accounts =
        ref.watch(activeAccountsProvider).valueOrNull ?? const <Account>[];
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
              child: _AvailableBalance(
                accounts: accounts,
                envelopeAvailable: totalAvailable,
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

/// The balance card, or a swipeable pager of them when there is more than one
/// account.
///
/// ## One account is not a carousel
///
/// With a single account there is no `PageView` and no dot row at all, rather
/// than a one-page pager with one dot. A dot row of one promises content that
/// does not exist, and it costs the user a swipe to find that out. The
/// affordance appears exactly when there is somewhere to swipe to.
///
/// ## With no accounts the card falls back to envelope totals
///
/// The onboarding bank step is skippable and the accounts screen starts empty,
/// so "no accounts" is a real state and not an error. A zeroed balance card
/// there would be a worse answer than the envelope-derived "available to spend"
/// this screen has always shown, which is still true and still useful.
class _AvailableBalance extends StatefulWidget {
  const _AvailableBalance({
    required this.accounts,
    required this.envelopeAvailable,
    required this.spentThisMonth,
  });

  /// Active accounts in display order. The first is the default one.
  final List<Account> accounts;

  /// Shown when [accounts] is empty: the envelope-derived headline figure.
  final Money envelopeAvailable;

  /// This month's spending, shown on every page.
  final Money spentThisMonth;

  @override
  State<_AvailableBalance> createState() => _AvailableBalanceState();
}

class _AvailableBalanceState extends State<_AvailableBalance> {
  final PageController _controller = PageController();

  int _page = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _AvailableBalance oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Deleting an account while the last page is showing would otherwise leave
    // the dot row lit past the end of the list.
    final int last = widget.accounts.isEmpty ? 0 : widget.accounts.length - 1;
    if (_page > last) setState(() => _page = last);
  }

  @override
  Widget build(BuildContext context) {
    final List<Account> accounts = widget.accounts;

    if (accounts.isEmpty) {
      return _BudgetSummaryCard(
        title: 'Available to spend',
        availableToSpend: widget.envelopeAvailable,
        spentThisMonth: widget.spentThisMonth,
      );
    }

    if (accounts.length == 1) {
      return _BudgetSummaryCard(
        title: accounts.single.displayName,
        availableToSpend: accounts.single.currentBalance,
        spentThisMonth: widget.spentThisMonth,
      );
    }

    return Column(
      children: [
        // A `PageView` demands a bounded height and this sits inside a
        // sliver, so the box is explicit. Every page is the same card, so one
        // height fits all of them.
        SizedBox(
          height: MediaQuery.textScalerOf(context).scale(_pagerBaseHeight),
          child: PageView.builder(
            key: homeAccountPagerKey,
            controller: _controller,
            itemCount: accounts.length,
            onPageChanged: (index) => setState(() => _page = index),
            itemBuilder: (context, index) => _BudgetSummaryCard(
              title: accounts[index].displayName,
              availableToSpend: accounts[index].currentBalance,
              spentThisMonth: widget.spentThisMonth,
            ),
          ),
        ),
        const SizedBox(height: Spacing.md),
        Row(
          key: homeAccountPageIndicatorKey,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (var i = 0; i < accounts.length; i++)
              Container(
                width: 8,
                height: 8,
                margin: const EdgeInsets.symmetric(horizontal: Spacing.xs),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: i == _page
                      ? AppColors.primary
                      : Theme.of(context).colorScheme.surfaceContainerHighest,
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// Height of one balance card at the default text scale: the card's own
/// vertical padding plus the two figures it stacks and the gap between them.
///
/// Written in [Spacing] terms rather than as a bare number, and scaled by
/// `MediaQuery.textScalerOf` at use. Everything inside the card is text, so a
/// constant box would overflow the moment somebody turns their font size up —
/// which is exactly the accessibility setting a budgeting app's largest number
/// should survive.
const double _pagerBaseHeight =
    Spacing.xl * 2 + Spacing.page * 2 + Spacing.xxl;

/// Key of the account pager. Absent with fewer than two accounts, which is what
/// makes "no swipe affordance for a single account" assertable.
const Key homeAccountPagerKey = ValueKey<String>('home-account-pager');

/// Key of the dot row under the pager. Absent for the same reason.
const Key homeAccountPageIndicatorKey =
    ValueKey<String>('home-account-page-indicator');

class _BudgetSummaryCard extends StatelessWidget {
  /// What the headline figure is: the account it belongs to, or the
  /// envelope-derived "Available to spend" when there is no account to name.
  final String title;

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
    required this.title,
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
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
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
