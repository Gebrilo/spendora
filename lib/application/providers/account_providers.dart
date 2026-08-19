import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/entities/account.dart';
import '../../domain/value_objects/entity_id.dart';
import 'repository_providers.dart';

/// Provider for all accounts.
final accountsProvider = FutureProvider<List<Account>>((ref) async {
  final repository = ref.watch(accountRepositoryProvider);
  return repository.getAll();
});

/// Provider for active accounts only.
final activeAccountsProvider = FutureProvider<List<Account>>((ref) async {
  final repository = ref.watch(accountRepositoryProvider);
  return repository.getActive();
});

/// Provider for the cash account.
final cashAccountProvider = FutureProvider<Account>((ref) async {
  final repository = ref.watch(accountRepositoryProvider);
  return repository.getCashAccount();
});

/// Provider for a specific account by ID.
final accountByIdProvider = FutureProvider.family<Account?, AccountId>((ref, id) async {
  final repository = ref.watch(accountRepositoryProvider);
  return repository.getById(id);
});

/// Stream provider for watching accounts.
final accountsStreamProvider = StreamProvider<List<Account>>((ref) {
  final repository = ref.watch(accountRepositoryProvider);
  return repository.watchAll();
});

/// Stream provider for watching active accounts.
final activeAccountsStreamProvider = StreamProvider<List<Account>>((ref) {
  final repository = ref.watch(accountRepositoryProvider);
  return repository.watchActive();
});
