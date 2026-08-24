/// The one place the opening-balance date is turned into a yes/no about a
/// single transaction.
///
/// [Account.openingBalanceDate] says which day [Account.openingBalance]
/// describes. Everything before that day is *already inside* the figure the
/// user typed, so applying it a second time counts the same money twice.
///
/// ## Why this is a shared function and not a `where` clause in three places
///
/// Three separate figures are derived from the same rows and are meant to agree
/// with each other:
///
/// * `deriveAccountBalance` - the balance on Home.
/// * `EnvelopeSpendSync` - how much of each envelope has been spent.
/// * `InsightsService` - the totals on the Insights screen.
///
/// The first two are the two halves of `deriveUnallocatedMoney`, which is
/// `accounts − envelopes` and which `BudgetCycleService._closeCycle` pays out
/// as real money at the end of a cycle. A copy of this rule that drifts in one
/// of them does not merely look wrong on a screen: the two sides stop
/// describing the same set of transactions, and the difference between them -
/// the pool - moves by exactly the rows the two copies disagree about. That is
/// silent, and it is banked.
///
/// The concrete case is a user who types "balance today" into the add-account
/// form and then lets a background scan read ninety days of SMS. With the rule
/// in only one of the three, their account balance is right while their
/// envelopes are spent down by purchases that balance already accounts for, and
/// the pool is understated by that spending. Understating is the safe
/// direction; being silently wrong is not a direction at all.
///
/// ## Which account's date
///
/// The account is passed in rather than read off `tx.accountId`, because the
/// two callers mean different things by it and both are right:
///
/// * `EnvelopeSpendSync` and `InsightsService` ask about a row's **own**
///   account. One envelope can hold rows from several accounts, each opened on
///   its own day or on no stated day at all, so there is no single date for an
///   envelope and assuming one would drop or admit whole accounts' worth of
///   rows at a time.
/// * `deriveAccountBalance` asks about the account it is deriving, which for a
///   transfer *into* that account is not the row's own account. The receiving
///   account's opening figure is the one that would double-count.
///
/// See [afterOpeningBalances] for the many-rows, many-accounts shape.
library;

import '../../../domain/entities/account.dart';
import '../../../domain/entities/transaction.dart';
import '../../../domain/value_objects/entity_id.dart';

/// Whether [tx] describes money that moved after [account] stated what it held.
///
/// A null [account] answers true. That is the "the row names an account this
/// caller could not resolve" case - a deleted account, or a list loaded before
/// the row was written - and there is no opening figure to be double-counted
/// against, so dropping the row would remove real spending from a total on the
/// strength of a missing lookup.
///
/// A null [Account.openingBalanceDate] answers true as well, and for a
/// different reason: it means "beginning of time". Every account migrated into
/// v8 carries null, having never stated a date, and so does anything created by
/// `demo_data_seeder` or `AccountRepositoryImpl`. Reading null as "exclude
/// everything" would empty every envelope and every insight total on the
/// morning of the upgrade. Null must apply everything, exactly as the app did
/// before v8.
///
/// A transaction dated **exactly on** the opening date is applied - hence
/// `!isBefore` rather than `isAfter`. [Account.openingBalanceDate]'s own
/// wording is that only transactions *before* the date are inside the figure,
/// and the date is an instant chosen for that: `openingBalanceInstant` in
/// `accounts_screen.dart` stores submission-time `DateTime.now()` when the user
/// picked today and midnight for any earlier day. Midnight on an earlier day is
/// the *start* of it, so that day's spending is still ahead of the figure;
/// flipping this to `isAfter` would swallow it.
bool countsAfterOpeningBalance(Account? account, Transaction tx) {
  final opening = account?.openingBalanceDate;
  if (opening == null) return true;
  return !tx.transactionDate.isBefore(opening);
}

/// [transactions], less the rows already inside their own account's opening
/// balance.
///
/// [accountsById] is looked up per row, so a list spanning several accounts
/// gets each row judged against the date its own account stated. Build it once
/// per sync with [indexAccountsById] - a lookup per *transaction* would be an
/// N+1 query on `EnvelopeSpendSync.sync`, which runs after every single
/// transaction the user enters.
List<Transaction> afterOpeningBalances(
  List<Transaction> transactions,
  Map<AccountId, Account> accountsById,
) {
  return transactions
      .where((tx) => countsAfterOpeningBalance(accountsById[tx.accountId], tx))
      .toList();
}

/// [accounts] keyed by id, for [afterOpeningBalances].
Map<AccountId, Account> indexAccountsById(Iterable<Account> accounts) {
  return {for (final account in accounts) account.id: account};
}
