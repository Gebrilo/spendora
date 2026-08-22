import 'dart:async';

import 'package:sqflite_sqlcipher/sqflite.dart';

import '../../domain/entities/account.dart';
import '../../domain/enums/account_type.dart';
import '../../domain/enums/currency.dart';
import '../../domain/repositories/account_repository.dart';
import '../../domain/value_objects/entity_id.dart';
import '../../domain/value_objects/money.dart';
import '../datasources/database_provider.dart';
import '../models/account_model.dart';

/// SQLite implementation of AccountRepository.
class AccountRepositoryImpl implements AccountRepository {
  final DatabaseProvider _databaseProvider;

  // Stream controllers for reactive updates
  final _allAccountsController = StreamController<List<Account>>.broadcast();
  final _activeAccountsController = StreamController<List<Account>>.broadcast();

  AccountRepositoryImpl({DatabaseProvider? databaseProvider})
      : _databaseProvider = databaseProvider ?? DatabaseProvider.instance;

  Future<Database> get _db => _databaseProvider.database;

  @override
  Future<List<Account>> getAll() async {
    final db = await _db;
    final maps = await db.query(
      'accounts',
      orderBy: 'display_order ASC, created_at ASC',
    );
    return maps.map((m) => AccountModel.fromMap(m).toEntity()).toList();
  }

  @override
  Future<List<Account>> getActive() async {
    final db = await _db;
    final maps = await db.query(
      'accounts',
      where: 'is_active = ?',
      whereArgs: [1],
      orderBy: 'display_order ASC, created_at ASC',
    );
    return maps.map((m) => AccountModel.fromMap(m).toEntity()).toList();
  }

  @override
  Future<Account?> getById(AccountId id) async {
    final db = await _db;
    final maps = await db.query(
      'accounts',
      where: 'id = ?',
      whereArgs: [id.value],
      limit: 1,
    );
    if (maps.isEmpty) return null;
    return AccountModel.fromMap(maps.first).toEntity();
  }

  @override
  Future<Account> getCashAccount() async {
    final db = await _db;
    final maps = await db.query(
      'accounts',
      where: 'type = ?',
      whereArgs: [AccountType.cash.name],
      limit: 1,
    );

    if (maps.isNotEmpty) {
      return AccountModel.fromMap(maps.first).toEntity();
    }

    // Create default cash account if not exists
    final cashAccount = Account.create(
      name: 'Cash',
      type: AccountType.cash,
      currency: Currency.egp,
    );
    return create(cashAccount);
  }

  @override
  Future<Account> create(Account account) async {
    final db = await _db;
    final model = AccountModel.fromEntity(account);
    await db.insert('accounts', model.toMap());
    _notifyListeners();
    return account;
  }

  @override
  Future<Account> update(Account account) async {
    final db = await _db;
    final model = AccountModel.fromEntity(account);
    await db.update(
      'accounts',
      model.toMap(),
      where: 'id = ?',
      whereArgs: [account.id.value],
    );
    _notifyListeners();
    return account;
  }

  @override
  Future<void> delete(AccountId id) async {
    final db = await _db;

    // One transaction, and the order inside it is the foreign keys' order, not
    // a preference. Every step has to run: skipping any one of them is what
    // used to make this throw `FOREIGN KEY constraint failed` - see
    // `AccountRepository.delete`.
    await db.transaction((txn) async {
      // 1. Splits, which reference the transactions about to go. Declared
      //    `ON DELETE CASCADE`, so SQLite would do this itself - done
      //    explicitly because the cascade only fires while `foreign_keys` is
      //    ON, and that pragma is per-connection.
      await txn.rawDelete('''
        DELETE FROM transaction_splits
        WHERE transaction_id IN (
          SELECT id FROM transactions WHERE account_id = ?
        )
      ''', [id.value]);

      // 2. Rows on *other* accounts that name this one as where the money
      //    went. They are not this account's history and are not deleted; only
      //    the reference is cleared, or the accounts foreign key would refuse
      //    the delete below on a row that has nothing else to do with it. An
      //    ATM withdrawal from a bank into a since-deleted cash account is the
      //    case that reaches this.
      await txn.rawUpdate('''
        UPDATE transactions
        SET transfer_to_account_id = NULL, updated_at = ?
        WHERE transfer_to_account_id = ? AND account_id != ?
      ''', [DateTime.now().toIso8601String(), id.value, id.value]);

      // 3. The account's own transactions.
      await txn.delete(
        'transactions',
        where: 'account_id = ?',
        whereArgs: [id.value],
      );

      // 4. The account itself, now unreferenced.
      await txn.delete(
        'accounts',
        where: 'id = ?',
        whereArgs: [id.value],
      );
    });

    _notifyListeners();
  }

  @override
  Future<void> reorder(List<AccountId> orderedIds) async {
    final db = await _db;

    await db.transaction((txn) async {
      for (var i = 0; i < orderedIds.length; i++) {
        await txn.update(
          'accounts',
          {'display_order': i, 'updated_at': DateTime.now().toIso8601String()},
          where: 'id = ?',
          whereArgs: [orderedIds[i].value],
        );
      }
    });

    _notifyListeners();
  }

  @override
  Stream<List<Account>> watchAll() {
    // Emit current state immediately
    getAll().then((accounts) {
      if (!_allAccountsController.isClosed) {
        _allAccountsController.add(accounts);
      }
    });
    return _allAccountsController.stream;
  }

  @override
  Stream<List<Account>> watchActive() {
    // Emit current state immediately
    getActive().then((accounts) {
      if (!_activeAccountsController.isClosed) {
        _activeAccountsController.add(accounts);
      }
    });
    return _activeAccountsController.stream;
  }

  void _notifyListeners() {
    getAll().then((accounts) {
      if (!_allAccountsController.isClosed) {
        _allAccountsController.add(accounts);
      }
    });
    getActive().then((accounts) {
      if (!_activeAccountsController.isClosed) {
        _activeAccountsController.add(accounts);
      }
    });
  }

  @override
  Future<void> updateBalance(AccountId id, Money newBalance) async {
    final db = await _db;
    await db.update(
      'accounts',
      {
        'current_balance_minor': newBalance.minorUnits,
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [id.value],
    );
    _notifyListeners();
  }

  void dispose() {
    _allAccountsController.close();
    _activeAccountsController.close();
  }
}
