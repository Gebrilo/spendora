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
  Future<void> delete(AccountId id, {bool deleteTransactions = false}) async {
    final db = await _db;

    await db.transaction((txn) async {
      if (deleteTransactions) {
        // Delete associated transaction splits first
        await txn.rawDelete('''
          DELETE FROM transaction_splits
          WHERE transaction_id IN (
            SELECT id FROM transactions WHERE account_id = ?
          )
        ''', [id.value]);

        // Delete transactions
        await txn.delete(
          'transactions',
          where: 'account_id = ?',
          whereArgs: [id.value],
        );
      }

      // Delete the account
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

  /// Updates account balance (called internally when transactions change).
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
