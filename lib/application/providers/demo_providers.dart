import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/demo/demo_data_seeder.dart';
import 'repository_providers.dart';

/// Provider for the demo data seeder.
///
/// Development aid only — seeding erases existing data. See
/// [DemoDataSeeder] for details.
final demoDataSeederProvider = Provider<DemoDataSeeder>((ref) {
  return DemoDataSeeder(
    databaseProvider: ref.watch(databaseProvider),
    accountRepository: ref.watch(accountRepositoryProvider),
    budgetPeriodRepository: ref.watch(budgetPeriodRepositoryProvider),
    envelopeRepository: ref.watch(envelopeRepositoryProvider),
    transactionRepository: ref.watch(transactionRepositoryProvider),
    envelopeSpendSync: ref.watch(envelopeSpendSyncProvider),
  );
});
