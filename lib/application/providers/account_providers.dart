import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/entities/account.dart';
import '../../domain/enums/currency.dart';
import '../../domain/value_objects/entity_id.dart';
import '../../domain/value_objects/money.dart';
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

/// Every piastre the user actually holds: the sum of the active accounts'
/// balances, or null when there is no account to answer with.
///
/// This is the money side of the budget, as against the envelope side that
/// `totalAllocatedProvider` and friends report. `unallocatedMoneyProvider`
/// subtracts one from the other to answer "is there anything left to put in a
/// new envelope?".
///
/// ## Null is "not known", and is not the same as zero
///
/// The onboarding bank step is skippable and the accounts screen starts empty,
/// so "no accounts" is an ordinary state. A user in it holds an amount this app
/// has no way to find out - and reporting that as a balance of zero would let
/// every budget figure derived from it state, wrongly and confidently, that
/// they have nothing. Callers must decide what to show for null; they must not
/// coalesce it to zero.
///
/// Null also covers the frame before the accounts have loaded, which is the same
/// answer for the same reason.
///
/// ## Inactive and foreign-currency accounts
///
/// Inactive accounts are left out, matching every other budget figure on Home:
/// an account the user has switched off is not money they are budgeting with.
///
/// Only accounts in [Currency.egp] are counted, and a foreign-currency account
/// is skipped rather than converted or added. `Money`'s operators throw on
/// mismatched currencies, so summing blind would crash the Home screen the
/// moment somebody added a USD account; and there is no exchange rate anywhere
/// in this app to convert one with. Every envelope figure is EGP by
/// construction (`Money.zeroEgp` throughout `budget_providers.dart`), so EGP is
/// the currency the two sides can be compared in. A multi-currency budget needs
/// rates and a chosen display currency, and is not in scope here.
final totalAccountBalanceProvider = Provider<Money?>((ref) {
  final accounts = ref.watch(activeAccountsProvider).valueOrNull;
  if (accounts == null || accounts.isEmpty) return null;

  var minorUnits = 0;
  for (final account in accounts) {
    if (account.currency != Currency.egp) continue;
    minorUnits += account.currentBalance.minorUnits;
  }
  return Money.egp(minorUnits);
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
