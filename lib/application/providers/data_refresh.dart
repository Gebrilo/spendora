import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'account_providers.dart';
import 'budget_providers.dart';
import 'insights_providers.dart';
import 'preferences_providers.dart';
import 'transaction_providers.dart';

/// Discards every cached answer that came from the database, so the next read
/// goes back to it.
///
/// ## Why anything needs this
///
/// The providers below are `FutureProvider`s: each resolves once and then holds
/// its value until something invalidates it. That is right for a screen reading
/// data the same screen changes, because [AccountActions] and friends invalidate
/// as they write.
///
/// It is wrong for everything written from *outside* the widget tree. Message
/// ingestion - a foreground SMS scan, the background scan task, a shared or
/// pasted message - writes transactions through the repositories and updates
/// `accounts.current_balance_minor` through `AccountBalanceSync`, and touches no
/// provider at all. So a salary SMS moved the stored balance while Home went on
/// showing the figure it had cached, and the user's own salary never appeared in
/// their total. Pull-to-refresh on Home, a returning app, and a finished scan
/// all now come through here.
///
/// ## Why a callback rather than a ref
///
/// `WidgetRef` (a screen) and `Ref` (a provider or notifier) both invalidate but
/// share no interface, and both kinds of caller need this. Taking the method
/// keeps one list of providers instead of one per caller shape - the list itself
/// being the thing that rots, since a provider added to the app and not to this
/// list is a screen that silently stops refreshing. Pass `ref.invalidate`.
///
/// Stream providers are deliberately absent: they are already live, and
/// invalidating one only drops and re-opens its subscription.
void refreshPersistedData(void Function(ProviderOrFamily provider) invalidate) {
  // Budget
  invalidate(currentBudgetPeriodProvider);
  invalidate(currentEnvelopesProvider);

  // Accounts - the balance on Home, and the total across every account.
  invalidate(accountsProvider);
  invalidate(activeAccountsProvider);

  // Transactions
  invalidate(recentTransactionsProvider);
  invalidate(needsReviewCountProvider);
  invalidate(needsReviewTransactionsProvider);

  // Insights
  invalidate(currentMonthSummaryProvider);
  invalidate(periodSummaryProvider);
  invalidate(topMerchantsProvider);
  invalidate(monthlyTrendProvider);

  // Preferences: the display name in the greeting, the cycle day the budget
  // period is derived from, and the alert thresholds.
  invalidate(userPreferencesProvider);
}
