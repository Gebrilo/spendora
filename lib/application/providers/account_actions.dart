import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/entities/account.dart';
import '../../domain/enums/account_type.dart';
import '../../domain/value_objects/entity_id.dart';
import '../../domain/value_objects/money.dart';
import 'account_providers.dart';
import 'repository_providers.dart';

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

  /// Deletes an account. Its transactions are kept unless
  /// [deleteTransactions] is set.
  Future<void> delete(
    AccountId id, {
    bool deleteTransactions = false,
  }) async {
    await _ref.read(accountRepositoryProvider).delete(
          id,
          deleteTransactions: deleteTransactions,
        );
    _invalidate();
  }

  void _invalidate() {
    _ref.invalidate(accountsProvider);
    _ref.invalidate(activeAccountsProvider);
  }
}

/// Provider for account write operations.
final accountActionsProvider = Provider<AccountActions>(AccountActions.new);
