import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/entities/budget_period.dart';
import '../../domain/entities/envelope.dart';
import '../../domain/value_objects/entity_id.dart';
import '../../domain/value_objects/money.dart';
import '../services/budget/budget_cycle_service.dart';
import 'account_providers.dart';
import 'preferences_providers.dart';
import 'repository_providers.dart';

/// Keeps the budget on the user's cycle, and closes a cycle when it ends.
final budgetCycleServiceProvider = Provider<BudgetCycleService>((ref) {
  return BudgetCycleService(
    periodRepository: ref.watch(budgetPeriodRepositoryProvider),
    envelopeRepository: ref.watch(envelopeRepositoryProvider),
    preferencesRepository: ref.watch(userPreferencesRepositoryProvider),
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

/// Money held in the envelopes: every envelope's balance, savings included.
///
/// The one budget total that does *not* exclude savings, and the reason
/// [_sumOverSpending] is not used for it. The three totals above answer "how
/// much have I got left to spend?", where a holiday fund is deliberately not
/// available. This one answers "how much of my money is already in an
/// envelope?", and money put aside for a holiday is emphatically in one. Leaving
/// savings out here would report the whole of every savings pot as unallocated
/// and invite the user to budget it a second time.
final totalEnvelopeBalanceProvider = Provider<Money>((ref) {
  final envelopes = ref.watch(currentEnvelopesProvider).valueOrNull;
  if (envelopes == null || envelopes.isEmpty) return Money.zeroEgp;

  var minorUnits = 0;
  for (final envelope in envelopes) {
    minorUnits += envelope.availableAmount.minorUnits;
  }
  return Money.egp(minorUnits);
});

/// Money the user holds that no envelope has claimed yet, or null when there is
/// no account to work it out from.
///
/// `money in accounts − money in envelopes`. Negative means over-allocated: the
/// envelopes between them promise more than there is to give.
///
/// ## Why this arithmetic and not "income − allocations"
///
/// Because the account balance and the envelope balances move together, so the
/// difference between them stays right without any bookkeeping of its own. Walk
/// a salary through it, on an account opened at zero:
///
/// | event | accounts | envelopes | unallocated |
/// |---|---|---|---|
/// | salary of 20,000 arrives | 20,000 | 0 | **20,000** |
/// | allocate 10,000 to Fuel | 20,000 | 10,000 | **10,000** |
/// | allocate 10,000 to Bills | 20,000 | 20,000 | **0** |
/// | spend 3,000 of Fuel | 17,000 | 17,000 | **0** |
/// | a third envelope is opened | 17,000 | 17,000 | **0** — nothing to fund it |
///
/// Spending moves both sides by the same amount and so leaves this figure
/// alone, which is what makes it mean "unbudgeted" rather than "unspent". An
/// uncategorised purchase reduces the account balance without touching any
/// envelope, so it comes out of here — correctly: money gone from the account
/// and claimed by no envelope is no longer available to budget.
///
/// Deriving it from income instead would need a running total of every salary
/// ever received, would ignore money the user already had when they installed
/// the app, and would drift the first time a message was missed.
///
/// ## Null rather than zero with no accounts
///
/// Inherited from [totalAccountBalanceProvider], and load-bearing: a user who
/// skipped the bank step holds an unknown amount, not nothing. Reporting zero
/// would put a "nothing left to budget" warning in front of every envelope they
/// created, on the strength of a figure this app has no evidence for. Callers
/// must show nothing, or say the figure is unknown - never fall back to zero.
final unallocatedMoneyProvider = Provider<Money?>((ref) {
  final held = ref.watch(totalAccountBalanceProvider);
  if (held == null) return null;
  return held - ref.watch(totalEnvelopeBalanceProvider);
});
