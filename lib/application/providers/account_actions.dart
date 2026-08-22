import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/entities/account.dart';
import '../../domain/enums/account_type.dart';
import '../../domain/value_objects/entity_id.dart';
import '../../domain/value_objects/money.dart';
import 'account_providers.dart';
import 'budget_providers.dart';
import 'insights_providers.dart';
import 'repository_providers.dart';
import 'transaction_providers.dart';

/// Write operations on accounts.
class AccountActions {
  final Ref _ref;

  AccountActions(this._ref);

  /// Creates an account.
  Future<Account> create({
    required String name,
    required AccountType type,
    String? institution,
    String? maskedCardDigits,
    Money? openingBalance,
  }) async {
    final account = await _ref.read(accountRepositoryProvider).create(
          Account.create(
            name: name.trim(),
            type: type,
            institution: institution?.trim().isEmpty ?? true
                ? null
                : institution!.trim(),
            maskedCardDigits: maskedCardDigits?.trim().isEmpty ?? true
                ? null
                : maskedCardDigits!.trim(),
            initialBalance: openingBalance,
          ),
        );

    _invalidate();
    return account;
  }

  /// Renames or re-types an existing account.
  Future<Account> update(
    Account account, {
    String? name,
    AccountType? type,
    String? institution,
    String? maskedCardDigits,
  }) async {
    final updated = await _ref.read(accountRepositoryProvider).update(
          account.copyWith(
            name: name?.trim(),
            type: type,
            institution: institution,
            maskedCardDigits: maskedCardDigits,
            updatedAt: DateTime.now(),
          ),
        );

    _invalidate();
    return updated;
  }

  /// Makes [id] the default account: the one Home opens on, and the one a
  /// hand-typed transaction is recorded against.
  ///
  /// Implemented as a reorder rather than a flag because "default" *is* first
  /// in display order — see [defaultAccountProvider]. Every account is passed
  /// through, not just the chosen one, so the rest keep a stable relative order
  /// instead of collapsing onto whatever `display_order` they already held.
  ///
  /// Ordering the full list from `getAll()` rather than only the active ones
  /// matters: leaving an inactive account out would hand it index 0 by
  /// omission, and reactivating it later would silently steal the default back.
  Future<void> setDefault(AccountId id) async {
    final repository = _ref.read(accountRepositoryProvider);
    final accounts = await repository.getAll();

    await repository.reorder([
      id,
      for (final account in accounts)
        if (account.id != id) account.id,
    ]);

    _invalidate();
  }

  /// How many transactions deleting [id] would destroy.
  ///
  /// Offered so the confirmation dialog can name the figure. Deleting an account
  /// takes its transactions with it - `AccountRepository.delete` explains why
  /// there is no other option - and that is not something to do to months of
  /// imported history without saying so first.
  Future<int> transactionCount(AccountId id) {
    return _ref.read(transactionRepositoryProvider).countByAccount(id);
  }

  /// Deletes an account and everything recorded against it.
  ///
  /// The two syncs afterwards are not housekeeping. The deleted transactions
  /// were counted in their envelopes' spent totals and, where they were
  /// transfers, in another account's balance; leaving those figures behind would
  /// show an envelope as spent down by money that no longer exists anywhere.
  Future<void> delete(AccountId id) async {
    // Read before the rows go, because afterwards there is nothing left to say
    // which envelopes were involved.
    final transactions =
        await _ref.read(transactionRepositoryProvider).getByAccount(id);
    final touchedEnvelopes = <EnvelopeId>{
      for (final transaction in transactions)
        if (transaction.envelopeId != null) transaction.envelopeId!,
    };

    await _ref.read(accountRepositoryProvider).delete(id);

    await _ref.read(envelopeSpendSyncProvider).syncAll(touchedEnvelopes);
    await _ref.read(accountBalanceSyncProvider).syncEvery();

    _invalidateAfterDelete();
  }

  void _invalidate() {
    _ref.invalidate(accountsProvider);
    _ref.invalidate(activeAccountsProvider);
  }

  /// Refreshes everything a delete can move, which is very nearly everything.
  ///
  /// Separate from [_invalidate] so that creating or renaming an account - which
  /// touches no transaction and no envelope - does not tear down the budget
  /// screens as well.
  void _invalidateAfterDelete() {
    _invalidate();
    _ref.invalidate(currentEnvelopesProvider);
    _ref.invalidate(recentTransactionsProvider);
    _ref.invalidate(needsReviewCountProvider);
    _ref.invalidate(currentMonthSummaryProvider);
    _ref.invalidate(periodSummaryProvider);
  }
}

/// Provider for account write operations.
final accountActionsProvider = Provider<AccountActions>(AccountActions.new);
