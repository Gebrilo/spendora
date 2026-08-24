import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../application/providers/providers.dart';
import '../../../application/services/budget/net_position.dart';
import '../../../core/theme/colors.dart';
import '../../../core/theme/spacing.dart';
import '../../../core/theme/typography.dart';
import '../../../domain/entities/account.dart';
import '../../../domain/enums/account_class.dart';
import '../../../domain/enums/currency.dart';
import '../../../domain/value_objects/entity_id.dart';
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
    // Money held but not yet in any envelope. Shown on the balance card because
    // it is the figure that decides whether a new envelope can be funded, and
    // the user should not have to open the envelope form to find it out.
    final unallocated = ref.watch(unallocatedMoneyProvider);
    final envelopesAsync = ref.watch(currentEnvelopesProvider);
    // The whole ordered list, not just the default one: index 0 *is* the
    // default (see `defaultAccountProvider`), and the rest are what the pager
    // swipes to. Reading the list once keeps the card the user lands on and the
    // pages behind it from being answered by two separate futures.
    final accounts =
        ref.watch(activeAccountsProvider).valueOrNull ?? const <Account>[];
    // Cash and credit are drawn by two different widgets because they are two
    // different kinds of fact. Before this split a card was simply another page
    // in the pager, so a card owing E£2,000 showed a headline balance of
    // −E£2,000 in the slot that means "money you can spend".
    // `== asset`, not `!isLiability`: this pager is "money you can spend", and
    // a class nobody has classified yet must not walk into it by default. See
    // `deriveNetPosition`, which states the same rule the same way.
    final cashAccounts = [
      for (final account in accounts)
        if (account.accountClass == AccountClass.asset) account,
    ];
    // Filtered to EGP as well as to liabilities, so the rows below the totals
    // are exactly the cards the totals were summed over. `deriveNetPosition`
    // skips foreign currency rather than converting it - there is no exchange
    // rate in this app - and listing a USD card under an EGP debt total would
    // silently invite the user to add the two up. Such a card is still on the
    // Accounts screen, where it is reported in its own currency.
    final creditCards = [
      for (final account in accounts)
        if (account.accountClass.isLiability && account.currency == Currency.egp)
          account,
    ];
    // Null means "not known", never zero: no EGP account on file, or a frame
    // where none has been read yet. Both leave the whole panel off rather than
    // flashing E£0.00 at somebody who has not told us anything - the same
    // idiom, and the same reason, as [unallocated] above.
    final netPosition = ref.watch(netPositionProvider);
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
      body: RefreshIndicator(
        onRefresh: () => _refresh(ref),
        child: CustomScrollView(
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
                  accounts: cashAccounts,
                  envelopeAvailable: totalAvailable,
                  spentThisMonth: totalSpent,
                  unallocated: unallocated,
                ),
              ),
            ),

            // What is owed on cards, and what the debt does to the net -
            // directly under the cash card, because the two halves are one
            // picture and a banner between them would break it in half.
            //
            // Two conditions, and today the second implies the first: an EGP
            // card in [creditCards] is an EGP account, which is exactly what
            // stops `deriveNetPosition` answering null. The null check is kept
            // anyway because it is the one that is true for the right reason.
            // Widen [creditCards] - to foreign cards, or to some later
            // liability that is not an account - and the implication goes,
            // leaving a panel of zeros claiming a net position nobody has
            // stated. `home_credit_test.dart` pins that pairing.
            if (netPosition != null && creditCards.isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    Spacing.screenPadding,
                    0,
                    Spacing.screenPadding,
                    Spacing.lg,
                  ),
                  child: _CreditPosition(
                    cards: creditCards,
                    position: netPosition,
                  ),
                ),
              )
            else
              const SliverToBoxAdapter(child: SizedBox.shrink()),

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
      ),
    );
  }

  /// Re-reads everything, then looks for bank messages that arrived since the
  /// last scan.
  ///
  /// Both halves are needed and neither is enough on its own. The re-read is
  /// what shows work already done - by the background scan task, or by a
  /// message shared into the app - because ingestion writes through the
  /// repositories and leaves every `FutureProvider` holding its cached answer.
  /// The scan is what finds a message nothing has read yet, which on a phone
  /// whose background work has been throttled is the salary SMS the user is
  /// pulling down to look for.
  ///
  /// Re-read first, so a pull still refreshes the screen where there is no
  /// inbox to scan - iOS, or a declined SMS permission. [smsEnabledProvider] is
  /// checked rather than letting the scan fail, because a failed scan leaves an
  /// error state behind that the import screen would then report.
  ///
  /// The scan publishes its own writes when it finishes; see [SmsScanNotifier].
  Future<void> _refresh(WidgetRef ref) async {
    refreshPersistedData(ref.invalidate);

    if (await ref.read(smsEnabledProvider.future)) {
      await ref.read(smsScanNotifierProvider.notifier).startScan();
    }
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
    required this.unallocated,
  });

  /// Active accounts in display order. The first is the default one.
  final List<Account> accounts;

  /// Shown when [accounts] is empty: the envelope-derived headline figure.
  final Money envelopeAvailable;

  /// This month's spending, shown on every page.
  final Money spentThisMonth;

  /// Money not yet in an envelope, shown on every page, or null when there is
  /// no account to work it out from - in which case the figure is left off the
  /// card rather than drawn as zero.
  ///
  /// Deliberately the same figure on each account's page, as [spentThisMonth]
  /// already is. It is a whole-budget number - the envelopes are not tied to
  /// one account - and slicing it per account would need envelopes to name the
  /// account that funds them, which they do not.
  final Money? unallocated;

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
        unallocated: widget.unallocated,
      );
    }

    if (accounts.length == 1) {
      return _BudgetSummaryCard(
        title: accounts.single.displayName,
        availableToSpend: accounts.single.currentBalance,
        spentThisMonth: widget.spentThisMonth,
        unallocated: widget.unallocated,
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
              unallocated: widget.unallocated,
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

  /// See [availableToSpend]. Goes negative when the envelopes between them
  /// promise more than the accounts hold, and `Money.format` carries the minus.
  ///
  /// Null leaves the figure off the card entirely: see
  /// `deriveUnallocatedMoney` on why that is not zero.
  final Money? unallocated;

  const _BudgetSummaryCard({
    required this.title,
    required this.availableToSpend,
    required this.spentThisMonth,
    required this.unallocated,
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
                child: _CardFigure(
                  label: 'Spent this month',
                  amount: spentThisMonth,
                ),
              ),
              if (unallocated != null)
                Expanded(
                  child: _CardFigure(
                    key: homeUnallocatedKey,
                    label: 'Left to budget',
                    amount: unallocated!,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// One labelled figure in the lower half of the balance card.
///
/// Extracted when the second one arrived: the two are the same shape, and the
/// pager needs every page to be exactly as tall as every other.
class _CardFigure extends StatelessWidget {
  const _CardFigure({
    super.key,
    required this.label,
    required this.amount,
  });

  final String label;
  final Money amount;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall?.copyWith(
            color: Colors.white.withOpacity(0.7),
          ),
        ),
        const SizedBox(height: Spacing.xs),
        MoneyText(
          // An over-allocated budget renders as "E£ -1,500.00" without any
          // help: `Money.format` always carries a minus, and `showSign` only
          // adds a plus to positives - which would be noise on the other figure
          // this widget draws.
          money: amount,
          style: MoneyTypography.displaySmall.copyWith(
            color: Colors.white,
          ),
        ),
      ],
    );
  }
}

/// Key of the "left to budget" figure on the balance card, so a test can assert
/// the figure without depending on the wording around it.
const Key homeUnallocatedKey = ValueKey<String>('home-unallocated');

/// The credit panel: what is owed across the cards, what could still be
/// borrowed, the cards themselves, and the net of cash against debt.
///
/// ## Why headroom is drawn here and nowhere else
///
/// Available credit is the bank's money, offered - not the user's, held. It
/// gets its own labelled figure and appears in no total that a user could read
/// as their own: not in the balance card above, not in "left to budget", and
/// not in [NetPosition.netPosition], which is `cash − debt` and stops there.
/// See `deriveNetPosition` for the walk-through of what happens when headroom
/// is treated as cash - the short version is that borrowing then reads as
/// losing money, and the debt gets counted twice.
///
/// ## What is drawn depends on what is known, in three separate places
///
/// The panel itself is absent unless `netPositionProvider` answered non-null
/// *and* there is at least one card - two conditions, because
/// `Account.availableCredit` returning null cannot tell "not a card" from "a
/// card with no limit on record", and the caller has to consult
/// `accountClass` to tell them apart.
///
/// Within the panel, the headroom total is absent when no card's limit is
/// known, and a card's own headroom row is absent when that card's limit is
/// not. Nothing stands in for either: zero would report a maxed-out card the
/// user must not pay down, and a dash is a figure-shaped hole that still reads
/// as an answer. A card with no limit is the common case today - every card
/// migrated from before v8 has none, and `AccountActions.create` passes none -
/// so this is the ordinary path and not the edge.
///
/// ## The headroom total is partial, and says so when it is
///
/// `NetPosition.totalAvailableCredit` sums only the cards whose limit is on
/// record. With some limits known and some not, the figure is true of a subset
/// and would read as true of all of them, so [homeCreditPartialLimitKey]
/// qualifies it. Suppressing the total entirely was the alternative and is
/// worse: it hides a real figure because a different card is undocumented.
class _CreditPosition extends StatelessWidget {
  const _CreditPosition({required this.cards, required this.position});

  /// The EGP liability accounts the totals in [position] were summed over.
  final List<Account> cards;

  /// Never null here: the screen leaves the whole panel off instead. See the
  /// class note.
  final NetPosition position;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bool anyLimitKnown = cards.any((card) => card.creditLimit != null);
    final bool everyLimitKnown = cards.every((card) => card.creditLimit != null);
    // Summed here rather than in `NetPosition` because it is a presentation
    // fact, not one of the four figures the dashboard reports: it exists to
    // pick a label, and folding it into the totals as a negative headroom is
    // precisely what `Account.availableCredit` now clamps away. The cards are
    // already filtered to EGP liabilities, so this addition cannot throw.
    final Money totalOverLimit = cards.fold(
      Money.zero(Currency.egp),
      (sum, card) => sum + _overLimitBy(card),
    );

    return Container(
      key: homeCreditCardsKey,
      padding: const EdgeInsets.all(Spacing.lg),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.credit_card,
                size: 18,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: Spacing.sm),
              Text('Credit cards', style: theme.textTheme.titleSmall),
            ],
          ),
          const SizedBox(height: Spacing.md),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _CreditFigure(
                  key: homeCreditOwedKey,
                  label: 'Owed',
                  amount: position.totalCreditDebt,
                ),
              ),
              if (anyLimitKnown)
                Expanded(
                  child: _headroom(
                    context,
                    available: position.totalAvailableCredit,
                    overBy: totalOverLimit,
                    availableKey: homeCreditAvailableKey,
                    overLimitKey: homeCreditOverLimitKey,
                    availableLabel: 'Available credit',
                  ),
                ),
            ],
          ),
          if (anyLimitKnown && !everyLimitKnown) ...[
            const SizedBox(height: Spacing.sm),
            Text(
              key: homeCreditPartialLimitKey,
              'Available credit counts only the cards with a limit on record.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          for (final card in cards) ...[
            const Divider(height: Spacing.xxl),
            _CreditCardRow(account: card),
          ],
          const Divider(height: Spacing.xxl),
          _CreditFigure(
            key: homeNetPositionKey,
            label: 'Net position',
            // `cash − debt`, worked out once in `NetPosition` so this screen
            // cannot invent a second definition of the subtraction. Negative
            // when the cards owe more than the accounts hold, and deliberately
            // not floored: being 20,000 underwater is the state a user most
            // needs shown.
            amount: position.netPosition,
            caption: 'Cash minus what you owe',
          ),
        ],
      ),
    );
  }
}

/// How far past its limit a card has been spent, or zero when it has not been.
///
/// The honest predicate is `outstandingBalance > creditLimit`, read off the two
/// figures the user is already shown, and it is the *only* way to recover this
/// fact: `Account.availableCredit` is clamped at zero, so it says "nothing
/// left" for a card at its limit and for one 10,000 past it alike. See that
/// getter for why the clamp is there - the short version is that unclamped,
/// this card's overage silently ate a different card's headroom out of the
/// total.
///
/// Zero, not null, for a card with no limit on record: "not over a limit we do
/// not know" is the right answer, and the caller drops the whole headroom slot
/// for such a card anyway.
Money _overLimitBy(Account account) {
  final limit = account.creditLimit;
  final owed = account.outstandingBalance;
  if (limit == null || owed == null || owed <= limit) {
    return Money.zero(account.currency);
  }
  return owed - limit;
}

/// The headroom figure, or the over-limit one when there is no headroom to
/// report and a card has been spent past its limit.
///
/// ## Why over-limit is a different figure and not a negative one
///
/// "Available: −E£10,000" asks the user to read a quantity of borrowing that
/// cannot be borrowed. The slot means *what you can still spend*, and the
/// answer there is nothing; how far past the limit they are is a different
/// fact, and the one that costs them a fee.
///
/// So the overage is not rendered as a sign on the headroom - it is used to
/// choose which of two labelled figures appears, and the amount is then shown
/// unsigned under the label that makes it true. Leaving a plain "available
/// E£0.00" standing was the other option and hides the overage entirely, which
/// is the one thing here the user has to act on.
///
/// The predicate used to be `availableCredit.isNegative`, and that stopped
/// working the day the getter learned to clamp. It is now [_overLimitBy],
/// which survives the clamp because it reads the limit and the debt directly.
///
/// ## Why [available] being zero is part of the condition
///
/// Per card the two always agree: a card past its limit has exactly zero
/// available, so the extra clause is true whenever the first one is. It earns
/// its place on the *totals* row, where [available] is a sum across cards and
/// [overBy] is a sum across different ones. A user with one card 10,000 over
/// and another with 38,000 genuinely free has 38,000 they can spend today, and
/// that is what the slot is for; replacing it with "over limit by 10,000"
/// would hide a real figure behind a fact the offending card's own row already
/// carries in red. Only when the headroom really is nil everywhere - which for
/// a single over-limit card is the whole story - does the total slot give way.
Widget _headroom(
  BuildContext context, {
  required Money available,
  required Money overBy,
  required Key availableKey,
  required Key overLimitKey,
  required String availableLabel,
}) {
  if (overBy.isPositive && available.isZero) {
    return _CreditFigure(
      key: overLimitKey,
      label: 'Over limit by',
      amount: overBy,
      color: AppColors.error,
    );
  }
  return _CreditFigure(
    key: availableKey,
    label: availableLabel,
    amount: available,
  );
}

/// One card: what it owes, its limit, and what is left on it.
///
/// The limit and the headroom drop out together when no limit is on record,
/// because they are the same missing fact stated twice. The debt does not: it
/// is derived from the balance, is known regardless, and is the figure the user
/// opened the app for.
class _CreditCardRow extends StatelessWidget {
  const _CreditCardRow({required this.account});

  final Account account;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // Both non-null for a liability, which the caller has already filtered to.
    final Money owed = account.outstandingBalance!;
    final Money? limit = account.creditLimit;
    final Money? available = account.availableCredit;

    return Column(
      key: homeCreditCardKey(account.id),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          account.displayName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodyMedium,
        ),
        const SizedBox(height: Spacing.sm),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              // Zero here is a real figure and not a stand-in: an overpaid card
              // owes nothing, and `Account.outstandingBalance` clamps rather
              // than letting the overpayment cancel another card's debt.
              child: _CreditFigure(label: 'Owed', amount: owed, small: true),
            ),
            if (limit != null)
              Expanded(
                child: _CreditFigure(label: 'Limit', amount: limit, small: true),
              ),
            if (available != null)
              Expanded(
                child: _headroom(
                  context,
                  available: available,
                  overBy: _overLimitBy(account),
                  availableKey: homeCreditCardAvailableKey(account.id),
                  overLimitKey: homeCreditCardOverLimitKey(account.id),
                  availableLabel: 'Available',
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// A labelled figure in the credit panel.
///
/// Separate from [_CardFigure], which draws white-on-gradient for the balance
/// card. Colours are the only difference and merging the two would mean a
/// widget that takes its whole palette as arguments.
class _CreditFigure extends StatelessWidget {
  const _CreditFigure({
    super.key,
    required this.label,
    required this.amount,
    this.caption,
    this.color,
    this.small = false,
  });

  final String label;
  final Money amount;

  /// A second line under the figure, saying what it is made of. Present on the
  /// net position, where "cash minus what you owe" is the difference between a
  /// figure the user can act on and one they would otherwise guess at.
  final String? caption;

  final Color? color;

  /// Card rows sit three-across under the totals, so their figures are a step
  /// down in size.
  final bool small;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: Spacing.xs),
        MoneyText(
          money: amount,
          style: (small
                  ? MoneyTypography.inline
                  : MoneyTypography.displaySmall)
              .copyWith(color: color ?? theme.colorScheme.onSurface),
        ),
        if (caption != null) ...[
          const SizedBox(height: Spacing.xs),
          Text(
            caption!,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }
}

/// Key of the credit panel. Absent when there is no card, and absent when
/// `netPositionProvider` answers null - the two states a test has to be able to
/// tell apart from the states where it is present.
const Key homeCreditCardsKey = ValueKey<String>('home-credit');

/// Key of the total owed across cards.
const Key homeCreditOwedKey = ValueKey<String>('home-credit-owed');

/// Key of the total headroom. Absent when no card's limit is on record, which
/// is what makes "a null limit is not zero" assertable.
const Key homeCreditAvailableKey = ValueKey<String>('home-credit-available');

/// Key of the total over-limit figure, which replaces
/// [homeCreditAvailableKey] when the cards have no headroom left between them
/// and at least one of them is past its limit. See [_headroom] for why both
/// halves of that are required.
const Key homeCreditOverLimitKey = ValueKey<String>('home-credit-over-limit');

/// Key of the note qualifying a headroom total that covers only some cards.
const Key homeCreditPartialLimitKey =
    ValueKey<String>('home-credit-partial-limit');

/// Key of the net position, so a test can pin `cash − debt` without reading it
/// off a figure that shares its wording.
const Key homeNetPositionKey = ValueKey<String>('home-net-position');

/// Key of one card's row.
Key homeCreditCardKey(AccountId id) => ValueKey<String>('home-card-${id.value}');

/// Key of one card's headroom figure. Absent exactly when that card's limit is
/// not on record, so a test can name the card it means rather than counting
/// figures on the screen.
Key homeCreditCardAvailableKey(AccountId id) =>
    ValueKey<String>('home-card-available-${id.value}');

/// Key of one card's over-limit figure, which replaces
/// [homeCreditCardAvailableKey] when that card is past its limit.
Key homeCreditCardOverLimitKey(AccountId id) =>
    ValueKey<String>('home-card-over-limit-${id.value}');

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
