import '../entities/account.dart';
import '../value_objects/entity_id.dart';
import '../value_objects/money.dart';

/// Repository interface for Account persistence.
abstract class AccountRepository {
  /// Retrieves all accounts, ordered by displayOrder.
  Future<List<Account>> getAll();

  /// Retrieves only active accounts.
  Future<List<Account>> getActive();

  /// Retrieves an account by ID.
  Future<Account?> getById(AccountId id);

  /// Retrieves the cash account (creates one if not exists).
  Future<Account> getCashAccount();

  /// Creates a new account.
  Future<Account> create(Account account);

  /// Updates an existing account.
  Future<Account> update(Account account);

  /// Deletes an account and optionally its transactions.
  Future<void> delete(AccountId id, {bool deleteTransactions = false});

  /// Updates display order for multiple accounts.
  Future<void> reorder(List<AccountId> orderedIds);

  /// Sets an account's current balance, touching no other column.
  ///
  /// On the interface because ingestion has to reconcile a balance after
  /// storing a transaction. The implementation existed and was documented
  /// "called internally when transactions change", but was unreachable through
  /// this interface and had no callers at all, so an account's balance was
  /// written once at creation and never moved again however many messages were
  /// imported.
  ///
  /// Deliberately not done through [update]: that writes the whole row from an
  /// entity read earlier, so it would carry a stale name or display order back
  /// over a concurrent edit. This writes one column.
  Future<void> updateBalance(AccountId id, Money newBalance);

  /// Watch all accounts for changes (reactive stream).
  Stream<List<Account>> watchAll();

  /// Watch active accounts for changes.
  Stream<List<Account>> watchActive();
}
