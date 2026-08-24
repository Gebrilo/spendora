import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/entities/budget_period.dart';
import '../../domain/entities/envelope.dart';
import '../../domain/value_objects/entity_id.dart';
import '../../domain/value_objects/money.dart';
import '../services/budget/budget_cycle_service.dart';
import '../services/budget/net_position.dart';
import '../services/budget/unallocated_money.dart';
import 'account_providers.dart';
import 'preferences_providers.dart';
import 'repository_providers.dart';

/// Keeps the budget on the user's cycle, and closes a cycle when it ends.
final budgetCycleServiceProvider = Provider<BudgetCycleService>((ref) {
  return BudgetCycleService(
    periodRepository: ref.watch(budgetPeriodRepositoryProvider),
    envelopeRepository: ref.watch(envelopeRepositoryProvider),
    preferencesRepository: ref.watch(userPreferencesRepositoryProvider),
    accountRepository: ref.watch(accountRepositoryProvider),
  );
});

/// Provider for the current budget period.
///
/// Goes through [BudgetCycleServiceProvider] rather than reading the repository
/// directly, because reading is what advances the budget: nothing else in the
/// app crosses a cycle boundary, and before this existed the period created on
/// first launch stayed current forever. The call is idempotent, so watching it
/// from several screens does not sweep the same money twice.
final currentBudgetPeriodProvider = FutureProvider<BudgetPeriod>((ref) async {
  return ref.watch(budgetCycleServiceProvider).ensureCurrentPeriod();
});

/// Provider for all budget periods.
final budgetPeriodsProvider = FutureProvider<List<BudgetPeriod>>((ref) async {
  final repository = ref.watch(budgetPeriodRepositoryProvider);
  return repository.getAll();
});

/// Stream provider for the current budget period.
final currentBudgetPeriodStreamProvider = StreamProvider<BudgetPeriod>((ref) {
  final repository = ref.watch(budgetPeriodRepositoryProvider);
  return repository.watchCurrent();
});

/// Provider for envelopes in the current period.
final currentEnvelopesProvider = FutureProvider<List<Envelope>>((ref) async {
  final periodAsync = ref.watch(currentBudgetPeriodProvider);
  final envelopeRepository = ref.watch(envelopeRepositoryProvider);

  return periodAsync.when(
    data: (period) => envelopeRepository.getActiveByBudgetPeriod(period.id),
    loading: () => <Envelope>[],
    error: (_, __) => <Envelope>[],
  );
});

/// The envelopes a transaction dated [date] may be filed in - the active
/// envelopes of the period containing that date, or none.
///
/// The counterpart to [currentEnvelopesProvider] for every screen that is
/// looking at a transaction rather than at the month. Both the review inbox and
/// the manual expense form used to offer the *current* period's envelopes
/// whatever the row was dated, and the form's date picker goes back five years,
/// so picking "Groceries" for a purchase from March filed it against March's
/// money into August's envelope - where `EnvelopeSpendSync` now refuses to count
/// it, making the choice a silent no-op. Offering the right list is what stops
/// the user making a choice the sum will ignore. See
/// `envelope_period_scope.dart`.
///
/// An empty list means the date falls in no period the user has: it predates
/// their budget history, and there is nothing to file it against. The screens
/// say so rather than falling back to today's envelopes, which is the behaviour
/// that caused the problem.
///
/// Goes through [currentBudgetPeriodProvider] for today's dates rather than
/// straight to `getByDate`, for two reasons. It is the only thing that advances
/// the budget, so a form opened after a cycle boundary sees the new period
/// rather than an empty list; and on a fresh install the current period does not
/// exist until something creates it, so a bare `getByDate(today)` would report
/// that the user has no envelopes on the very day they made some.
///
/// `autoDispose`, unlike the id-keyed families around it, because the key is a
/// date: an id family has one entry per row that exists, and this one would
/// otherwise keep an entry per distinct instant any screen ever asked about.
final envelopesForDateProvider =
    FutureProvider.autoDispose.family<List<Envelope>, DateTime>(
        (ref, date) async {
  final envelopeRepository = ref.watch(envelopeRepositoryProvider);
  final current = await ref.watch(currentBudgetPeriodProvider.future);

  final period = current.containsDate(date)
      ? current
      : await ref.watch(budgetPeriodRepositoryProvider).getByDate(date);
  if (period == null) return const [];

  return envelopeRepository.getActiveByBudgetPeriod(period.id);
});

/// Provider for a specific envelope by ID.
final envelopeByIdProvider = FutureProvider.family<Envelope?, EnvelopeId>((ref, id) async {
  final repository = ref.watch(envelopeRepositoryProvider);
  return repository.getById(id);
});

/// Sums [amount] over the current period's *spending* envelopes.
///
/// Savings envelopes are excluded from all three budget totals below, and
/// that exclusion is the point of this helper rather than an optimisation.
/// The figures feed the Home screen's "available" and "spent" headline, which
/// answer "how much have I got left to spend this month?". Money deliberately
/// put aside in a holiday fund is not available to spend - rolling it in would
/// overstate what the user can safely spend by exactly the amount they were
/// trying to protect. Its withdrawals are not month's spending either.
///
/// [totalSavedProvider] reports the savings side separately.
Money _sumOverSpending(
  Ref ref,
  Money Function(Envelope envelope) amount,
) {
  final envelopesAsync = ref.watch(currentEnvelopesProvider);
  return envelopesAsync.whenOrNull(
        data: (envelopes) {
          final spending = envelopes.where((e) => !e.isSavings);
          if (spending.isEmpty) return Money.zeroEgp;
          return spending.map(amount).reduce((a, b) => a + b);
        },
      ) ??
      Money.zeroEgp;
}

/// Computed provider for total allocated amount, across spending envelopes.
final totalAllocatedProvider = Provider<Money>((ref) {
  return _sumOverSpending(ref, (e) => e.allocatedAmount);
});

/// Computed provider for total spent amount, across spending envelopes.
final totalSpentProvider = Provider<Money>((ref) {
  return _sumOverSpending(ref, (e) => e.spentAmount);
});

/// Computed provider for total available amount, across spending envelopes.
final totalAvailableProvider = Provider<Money>((ref) {
  return _sumOverSpending(ref, (e) => e.availableAmount);
});

/// Computed provider for the total put by across savings envelopes.
///
/// The counterpart to the three above: what the budget totals leave out, so
/// that money set aside is reportable rather than simply invisible.
final totalSavedProvider = Provider<Money>((ref) {
  final envelopesAsync = ref.watch(currentEnvelopesProvider);
  return envelopesAsync.whenOrNull(
        data: (envelopes) {
          final savings = envelopes.where((e) => e.isSavings);
          if (savings.isEmpty) return Money.zeroEgp;
          return savings.map((e) => e.savedAmount).reduce((a, b) => a + b);
        },
      ) ??
      Money.zeroEgp;
});

/// Money the user holds that no envelope has claimed yet, or null when there
/// is no account to work it out from - Home's *Left to budget*.
///
/// Thin on purpose. The arithmetic and the whole of the reasoning behind it -
/// why it is `accounts - envelopes`, why savings count as allocated, why
/// foreign currency is skipped, and why an empty answer is null rather than
/// zero - live on [deriveUnallocatedMoney], which is where both callers get it
/// from: `BudgetCycleService` is a plain class with no `Ref`, so it banks the
/// same figure at the end of a cycle without going through this provider.
///
/// `currentEnvelopesProvider` supplies the period's unarchived envelopes, which
/// is the right list *for this caller* - it matches what the rest of Home
/// counts. It is not the right list for every caller; see the function on why
/// the cycle sweep must pass the archive-inclusive one instead.
///
/// ## What the two loading frames answer
///
/// They are not treated alike, and the asymmetry is inherited unchanged from
/// the two totals this replaced.
///
/// Accounts still loading answer null, the same as no accounts at all, for the
/// same reason: not known is not nothing.
///
/// Envelopes still loading are treated as *no envelopes*, so nothing is
/// subtracted and the whole account balance is briefly reported as spare. For
/// one frame the pool is overstated. That is the behaviour of the envelope
/// total this replaced, carried over deliberately rather than fixed inside a
/// refactor - but it is a real overstatement, and not an application of the
/// rule above.
final unallocatedMoneyProvider = Provider<Money?>((ref) {
  return deriveUnallocatedMoney(
    activeAccounts: ref.watch(activeAccountsProvider).valueOrNull ?? const [],
    periodEnvelopes:
        ref.watch(currentEnvelopesProvider).valueOrNull ?? const [],
  );
});

/// What the user holds, what they owe, what they could still borrow, and the
/// net of the first two — or null when there is no account to work them out
/// from.
///
/// Thin on purpose. The arithmetic and the whole of the reasoning behind it -
/// why a credit limit is not an asset, why the four figures are reported
/// separately rather than netted early, why an overpaid card owes zero, why
/// foreign currency is skipped, and why nothing to sum answers null rather than
/// zeros - live on [deriveNetPosition].
///
/// Reads `activeAccountsProvider` for the same reason every other budget figure
/// does: an account the user has switched off is neither money they are
/// spending from nor debt they are carrying.
///
/// A loading frame has no accounts and so answers null, matching
/// [unallocatedMoneyProvider] and matching the empty case - "not known" is the
/// honest answer for a frame with nothing read yet, and the alternative would
/// flash a zero net position on every cold start.
final netPositionProvider = Provider<NetPosition?>((ref) {
  return deriveNetPosition(
    activeAccounts: ref.watch(activeAccountsProvider).valueOrNull ?? const [],
  );
});
