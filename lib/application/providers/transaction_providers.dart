import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/entities/transaction.dart';
import '../../domain/enums/transaction_status.dart';
import '../../domain/repositories/transaction_repository.dart';
import '../../domain/value_objects/entity_id.dart';
import 'budget_providers.dart';
import 'repository_providers.dart';

/// Provider for recent transactions (current period).
final recentTransactionsProvider = FutureProvider<List<Transaction>>((ref) async {
  final repository = ref.watch(transactionRepositoryProvider);
  final periodAsync = ref.watch(currentBudgetPeriodProvider);

  return periodAsync.when(
    data: (period) => repository.getFiltered(TransactionFilter(
      startDate: period.startDate,
      endDate: period.endDate,
      limit: 50,
    )),
    loading: () => <Transaction>[],
    error: (_, __) => <Transaction>[],
  );
});

/// Provider for transactions needing review.
final needsReviewTransactionsProvider = FutureProvider<List<Transaction>>((ref) async {
  final repository = ref.watch(transactionRepositoryProvider);
  return repository.getNeedsReview();
});

/// Provider for the count of transactions needing review.
final needsReviewCountProvider = FutureProvider<int>((ref) async {
  final repository = ref.watch(transactionRepositoryProvider);
  return repository.getNeedsReviewCount();
});

/// Stream provider for the count of transactions needing review.
final needsReviewCountStreamProvider = StreamProvider<int>((ref) {
  final repository = ref.watch(transactionRepositoryProvider);
  return repository.watchNeedsReviewCount();
});

/// Provider for transactions by account.
final transactionsByAccountProvider = FutureProvider.family<List<Transaction>, AccountId>((ref, accountId) async {
  final repository = ref.watch(transactionRepositoryProvider);
  return repository.getByAccount(accountId);
});

/// Provider for transactions by envelope.
final transactionsByEnvelopeProvider = FutureProvider.family<List<Transaction>, EnvelopeId>((ref, envelopeId) async {
  final repository = ref.watch(transactionRepositoryProvider);
  return repository.getByEnvelope(envelopeId);
});

/// Provider for a specific transaction by ID.
final transactionByIdProvider = FutureProvider.family<Transaction?, TransactionId>((ref, id) async {
  final repository = ref.watch(transactionRepositoryProvider);
  return repository.getById(id);
});
