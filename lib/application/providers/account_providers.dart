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

/// The account Home opens on, or null while none exists.
///
/// ## What "default" means
///
/// The first *active* account in display order — which is exactly the rule
/// `TransactionActions._defaultAccountId()` already applies when it decides
/// which account a hand-typed transaction belongs to. Making Home invent a
/// second, different notion of "default" would mean the balance the user is
/// looking at and the account their next manual entry lands in could be two
/// different banks.
///
/// The rule is deliberately not a stored `isDefault` flag on [Account]. Display
/// order is already persisted, already user-visible, and already the tie-break
/// everywhere else, so a flag would be a second source of truth that could
/// disagree with it — and `Account.create` defaults `displayOrder` to 0, so a
/// newly added account would need the flag cleared on every sibling to avoid
/// two defaults at once.
///
/// It is selectable rather than merely emergent: `AccountActions.setDefault`
/// moves an account to the front of the order, and Settings then Bank Accounts
/// offers it on every account that is not already there.
final defaultAccountProvider = FutureProvider<Account?>((ref) async {
  final accounts = await ref.watch(activeAccountsProvider.future);
  return accounts.isEmpty ? null : accounts.first;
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
