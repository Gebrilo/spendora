import '../entities/account.dart';
import '../value_objects/entity_id.dart';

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

  /// Watch all accounts for changes (reactive stream).
  Stream<List<Account>> watchAll();

  /// Watch active accounts for changes.
  Stream<List<Account>> watchActive();
}
