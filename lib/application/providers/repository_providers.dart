import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/datasources/database_provider.dart';
import '../../data/repositories/account_repository_impl.dart';
import '../../data/repositories/budget_period_repository_impl.dart';
import '../../data/repositories/card_repository_impl.dart';
import '../../data/repositories/envelope_repository_impl.dart';
import '../../data/repositories/merchant_rule_repository_impl.dart';
import '../../data/repositories/transaction_repository_impl.dart';
import '../../domain/repositories/account_repository.dart';
import '../../domain/repositories/budget_period_repository.dart';
import '../../domain/repositories/card_repository.dart';
import '../../domain/repositories/envelope_repository.dart';
import '../../domain/repositories/merchant_rule_repository.dart';
import '../../domain/repositories/transaction_repository.dart';
import '../services/budget/account_balance_sync.dart';
import '../services/budget/envelope_spend_sync.dart';
import 'notification_providers.dart';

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

/// Provider for CardRepository.
///
/// Nothing derived hangs off this and no stream is broadcast from it: a card
/// holds no balance, so unlike an account it never changes behind the user's
/// back. See `CardRepositoryImpl`.
final cardRepositoryProvider = Provider<CardRepository>((ref) {
  final db = ref.watch(databaseProvider);
  return CardRepositoryImpl(databaseProvider: db);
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
///
/// The two callbacks are what turn a threshold crossing into a notification.
/// Both live in `NotificationDispatcher`, which owns the policy this service
/// deliberately refuses to hold: whether `notifyEnvelopeThreshold` is on (read
/// inside the callback, so the service's level bookkeeping runs either way and
/// a re-enabled preference cannot replay a crossing the user already passed),
/// and whether the body may name the envelope and the figure.
///
/// `warnPercentReader` is invoked once per envelope, so it reads through
/// `userPreferencesProvider` rather than straight from the repository: one
/// round-trip per `syncAll` instead of one per envelope. See
/// `NotificationDispatcher.envelopeWarnPercent`.
final envelopeSpendSyncProvider = Provider<EnvelopeSpendSync>((ref) {
  final dispatcher = ref.watch(notificationDispatcherProvider);
  return EnvelopeSpendSync(
    envelopeRepository: ref.watch(envelopeRepositoryProvider),
    transactionRepository: ref.watch(transactionRepositoryProvider),
    accountRepository: ref.watch(accountRepositoryProvider),
    periodRepository: ref.watch(budgetPeriodRepositoryProvider),
    onAlert: dispatcher.envelopeThresholdCrossed,
    warnPercentReader: dispatcher.envelopeWarnPercent,
  );
});

/// Provider for the account balance synchronizer.
///
/// No callbacks and no policy: unlike `envelopeSpendSyncProvider` below, this
/// service only derives a figure and stores it, so there is nothing for the
/// wiring to decide.
final accountBalanceSyncProvider = Provider<AccountBalanceSync>((ref) {
  return AccountBalanceSync(
    accountRepository: ref.watch(accountRepositoryProvider),
    transactionRepository: ref.watch(transactionRepositoryProvider),
  );
});
