import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/entities/budget_period.dart';
import '../../domain/entities/envelope.dart';
import '../../domain/value_objects/entity_id.dart';
import '../../domain/value_objects/money.dart';
import 'repository_providers.dart';

/// Provider for the current budget period.
final currentBudgetPeriodProvider = FutureProvider<BudgetPeriod>((ref) async {
  final repository = ref.watch(budgetPeriodRepositoryProvider);
  return repository.getCurrent();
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

/// Computed provider for total allocated amount.
final totalAllocatedProvider = Provider<Money>((ref) {
  final envelopesAsync = ref.watch(currentEnvelopesProvider);
  return envelopesAsync.whenOrNull(
        data: (envelopes) {
          if (envelopes.isEmpty) return Money.zeroEgp;
          return envelopes.map((e) => e.allocatedAmount).reduce((a, b) => a + b);
        },
      ) ??
      Money.zeroEgp;
});

/// Computed provider for total spent amount.
final totalSpentProvider = Provider<Money>((ref) {
  final envelopesAsync = ref.watch(currentEnvelopesProvider);
  return envelopesAsync.whenOrNull(
        data: (envelopes) {
          if (envelopes.isEmpty) return Money.zeroEgp;
          return envelopes.map((e) => e.spentAmount).reduce((a, b) => a + b);
        },
      ) ??
      Money.zeroEgp;
});

/// Computed provider for total available amount.
final totalAvailableProvider = Provider<Money>((ref) {
  final envelopesAsync = ref.watch(currentEnvelopesProvider);
  return envelopesAsync.whenOrNull(
        data: (envelopes) {
          if (envelopes.isEmpty) return Money.zeroEgp;
          return envelopes.map((e) => e.availableAmount).reduce((a, b) => a + b);
        },
      ) ??
      Money.zeroEgp;
});
