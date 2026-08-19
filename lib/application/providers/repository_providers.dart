import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/datasources/database_provider.dart';
import '../../data/repositories/account_repository_impl.dart';
import '../../data/repositories/budget_period_repository_impl.dart';
import '../../data/repositories/envelope_repository_impl.dart';
import '../../data/repositories/merchant_rule_repository_impl.dart';
import '../../data/repositories/transaction_repository_impl.dart';
import '../../domain/repositories/account_repository.dart';
import '../../domain/repositories/budget_period_repository.dart';
import '../../domain/repositories/envelope_repository.dart';
import '../../domain/repositories/merchant_rule_repository.dart';
import '../../domain/repositories/transaction_repository.dart';
import '../services/budget/envelope_spend_sync.dart';

/// Provider for the database.
final databaseProvider = Provider<DatabaseProvider>((ref) {
  return DatabaseProvider.instance;
});

/// Provider for AccountRepository.
final accountRepositoryProvider = Provider<AccountRepository>((ref) {
  final db = ref.watch(databaseProvider);
  return AccountRepositoryImpl(databaseProvider: db);
});

/// Provider for BudgetPeriodRepository.
final budgetPeriodRepositoryProvider = Provider<BudgetPeriodRepository>((ref) {
  final db = ref.watch(databaseProvider);
  return BudgetPeriodRepositoryImpl(databaseProvider: db);
});

/// Provider for EnvelopeRepository.
final envelopeRepositoryProvider = Provider<EnvelopeRepository>((ref) {
  final db = ref.watch(databaseProvider);
  return EnvelopeRepositoryImpl(databaseProvider: db);
});

/// Provider for TransactionRepository.
final transactionRepositoryProvider = Provider<TransactionRepository>((ref) {
  final db = ref.watch(databaseProvider);
  return TransactionRepositoryImpl(databaseProvider: db);
});

/// Provider for MerchantRuleRepository.
final merchantRuleRepositoryProvider = Provider<MerchantRuleRepository>((ref) {
  return MerchantRuleRepositoryImpl(
    databaseProvider: ref.watch(databaseProvider),
  );
});

/// Provider for the envelope spend synchronizer.
final envelopeSpendSyncProvider = Provider<EnvelopeSpendSync>((ref) {
  return EnvelopeSpendSync(
    envelopeRepository: ref.watch(envelopeRepositoryProvider),
    transactionRepository: ref.watch(transactionRepositoryProvider),
  );
});
