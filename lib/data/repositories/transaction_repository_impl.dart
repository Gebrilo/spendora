import 'dart:async';

import 'package:sqflite_sqlcipher/sqflite.dart' hide Transaction;

import '../../domain/entities/transaction.dart';
import '../../domain/enums/transaction_status.dart';
import '../../domain/repositories/transaction_repository.dart';
import '../../domain/value_objects/entity_id.dart';
import '../datasources/database_provider.dart';
import '../models/transaction_model.dart';

/// SQLite implementation of TransactionRepository.
class TransactionRepositoryImpl implements TransactionRepository {
  final DatabaseProvider _databaseProvider;

  final _needsReviewController = StreamController<List<Transaction>>.broadcast();
  final _needsReviewCountController = StreamController<int>.broadcast();

  TransactionRepositoryImpl({DatabaseProvider? databaseProvider})
      : _databaseProvider = databaseProvider ?? DatabaseProvider.instance;

  Future<Database> get _db => _databaseProvider.database;

  @override
  Future<List<Transaction>> getFiltered(TransactionFilter filter) async {
    final db = await _db;

    final where = <String>[];
    final whereArgs = <dynamic>[];

    if (filter.accountId != null) {
      where.add('account_id = ?');
      whereArgs.add(filter.accountId!.value);
    }

    if (filter.envelopeId != null) {
      where.add('envelope_id = ?');
      whereArgs.add(filter.envelopeId!.value);
    }

    if (filter.status != null) {
      where.add('status = ?');
      whereArgs.add(filter.status!.name);
    }

    if (filter.startDate != null) {
      where.add('transaction_date >= ?');
      whereArgs.add(filter.startDate!.toIso8601String());
    }

    if (filter.endDate != null) {
      where.add('transaction_date <= ?');
      whereArgs.add(filter.endDate!.toIso8601String());
    }

    if (filter.merchantSearch != null && filter.merchantSearch!.isNotEmpty) {
      where.add('(merchant_normalized LIKE ? OR merchant_raw LIKE ?)');
      final searchPattern = '%${filter.merchantSearch}%';
      whereArgs.addAll([searchPattern, searchPattern]);
    }

    final maps = await db.query(
      'transactions',
      where: where.isEmpty ? null : where.join(' AND '),
      whereArgs: whereArgs.isEmpty ? null : whereArgs,
      orderBy: 'transaction_date DESC, created_at DESC',
      limit: filter.limit,
      offset: filter.offset,
    );

    return maps.map((m) => TransactionModel.fromMap(m).toEntity()).toList();
  }

  @override
  Future<List<Transaction>> getByAccount(AccountId accountId) async {
    return getFiltered(TransactionFilter(accountId: accountId));
  }

  @override
  Future<int> countByAccount(AccountId accountId) async {
    final db = await _db;
    final result = await db.rawQuery(
      'SELECT COUNT(*) as count FROM transactions WHERE account_id = ?',
      [accountId.value],
    );
    return (result.first['count'] as int?) ?? 0;
  }

  /// The SQL behind [getAffectingAccount], named so a test can pin it.
  ///
  /// Extracted for the same reason as [latestWithReportedBalanceSql]: the
  /// `OR transfer_to_account_id = ?` is the whole point of the query and
  /// dropping it would leave every balance quietly wrong - cash withdrawn from
  /// a bank would never arrive in the cash account - while every test that
  /// mocks this method stayed green.
  ///
  /// Both placeholders bind the same account id. Written twice rather than once
  /// because sqflite binds positionally, and a named parameter is not available
  /// on this path.
  static const affectingAccountSql = '''
SELECT * FROM transactions
WHERE account_id = ? OR transfer_to_account_id = ?
ORDER BY transaction_date ASC, created_at ASC
''';

  @override
  Future<List<Transaction>> getAffectingAccount(AccountId accountId) async {
    final db = await _db;
    final maps = await db.rawQuery(
      affectingAccountSql,
      [accountId.value, accountId.value],
    );
    return maps.map((m) => TransactionModel.fromMap(m).toEntity()).toList();
  }

  @override
  Future<List<Transaction>> getByEnvelope(EnvelopeId envelopeId) async {
    return getFiltered(TransactionFilter(envelopeId: envelopeId));
  }

  @override
  Future<List<Transaction>> getNeedsReview() async {
    return getFiltered(
      const TransactionFilter(status: TransactionStatus.needsReview),
    );
  }

  @override
  Future<Transaction?> getById(TransactionId id) async {
    final db = await _db;
    final maps = await db.query(
      'transactions',
      where: 'id = ?',
      whereArgs: [id.value],
      limit: 1,
    );
    if (maps.isEmpty) return null;
    return TransactionModel.fromMap(maps.first).toEntity();
  }

  @override
  Future<bool> existsByHash(String sourceReferenceHash) async {
    final db = await _db;
    final result = await db.query(
      'transactions',
      columns: ['id'],
      where: 'source_reference_hash = ?',
      whereArgs: [sourceReferenceHash],
      limit: 1,
    );
    return result.isNotEmpty;
  }

  @override
  Future<Transaction?> findByHash(String sourceReferenceHash) async {
    final db = await _db;
    final maps = await db.query(
      'transactions',
      where: 'source_reference_hash = ?',
      whereArgs: [sourceReferenceHash],
      limit: 1,
    );
    if (maps.isEmpty) return null;
    return TransactionModel.fromMap(maps.first).toEntity();
  }

  /// The SQL behind [latestWithReportedBalance], named so a test can pin it.
  ///
  /// Extracted for one reason: `DESC` mistyped as `ASC` would silently pick the
  /// *oldest* balance-bearing transaction, so Home would show a stale balance
  /// and every existing test would stay green - the unit tests for
  /// reconciliation mock this query rather than run it.
  ///
  /// `ORDER BY transaction_date DESC` needs no date parsing because
  /// transaction_date holds an ISO-8601 string, and ISO-8601 sorts
  /// lexicographically in the same order as chronologically. That is the whole
  /// reason a text column can be ordered as a date here.
  ///
  /// The status is interpolated rather than bound because it is an enum name
  /// fixed at compile time, never user input, so there is nothing to inject -
  /// and reading it from the enum means renaming the value cannot leave this
  /// string behind. `account_id` is real data and stays a bound parameter.
  static final latestWithReportedBalanceSql = '''
SELECT * FROM transactions
WHERE account_id = ?
  AND reported_balance_minor IS NOT NULL
  AND status != '${TransactionStatus.ignored.name}'
ORDER BY transaction_date DESC
LIMIT 1
''';

  @override
  Future<Transaction?> latestWithReportedBalance(AccountId accountId) async {
    final db = await _db;
    final maps = await db.rawQuery(
      latestWithReportedBalanceSql,
      [accountId.value],
    );
    if (maps.isEmpty) return null;
    return TransactionModel.fromMap(maps.first).toEntity();
  }

  @override
  Future<List<Transaction>> getByDateRange(
    DateTime startDate,
    DateTime endDate,
  ) async {
    return getFiltered(
      TransactionFilter(startDate: startDate, endDate: endDate),
    );
  }

  @override
  Future<Transaction> create(Transaction transaction) async {
    final db = await _db;
    final model = TransactionModel.fromEntity(transaction);
    await db.insert('transactions', model.toMap());
    _notifyListeners();
    return transaction;
  }

  @override
  Future<Transaction> update(Transaction transaction) async {
    final db = await _db;
    final model = TransactionModel.fromEntity(transaction);
    await db.update(
      'transactions',
      model.toMap(),
      where: 'id = ?',
      whereArgs: [transaction.id.value],
    );
    _notifyListeners();
    return transaction;
  }

  @override
  Future<Transaction> confirm(TransactionId id) async {
    final transaction = await getById(id);
    if (transaction == null) {
      throw StateError('Transaction not found: ${id.value}');
    }
    return update(transaction.copyWith(status: TransactionStatus.confirmed));
  }

  @override
  Future<Transaction> ignore(TransactionId id) async {
    final transaction = await getById(id);
    if (transaction == null) {
      throw StateError('Transaction not found: ${id.value}');
    }
    return update(transaction.copyWith(status: TransactionStatus.ignored));
  }

  @override
  Future<void> delete(TransactionId id) async {
    final db = await _db;

    await db.transaction((txn) async {
      // Delete splits first
      await txn.delete(
        'transaction_splits',
        where: 'transaction_id = ?',
        whereArgs: [id.value],
      );

      // Delete transaction
      await txn.delete(
        'transactions',
        where: 'id = ?',
        whereArgs: [id.value],
      );
    });

    _notifyListeners();
  }

  @override
  Future<int> getNeedsReviewCount() async {
    final db = await _db;
    final result = await db.rawQuery(
      'SELECT COUNT(*) as count FROM transactions WHERE status = ?',
      [TransactionStatus.needsReview.name],
    );
    return (result.first['count'] as int?) ?? 0;
  }

  @override
  Stream<List<Transaction>> watchFiltered(TransactionFilter filter) {
    // For now, return a simple stream that emits on changes
    // In production, consider using a more sophisticated approach
    final controller = StreamController<List<Transaction>>.broadcast();

    getFiltered(filter).then((transactions) {
      if (!controller.isClosed) {
        controller.add(transactions);
      }
    });

    return controller.stream;
  }

  @override
  Stream<List<Transaction>> watchNeedsReview() {
    getNeedsReview().then((transactions) {
      if (!_needsReviewController.isClosed) {
        _needsReviewController.add(transactions);
      }
    });
    return _needsReviewController.stream;
  }

  @override
  Stream<int> watchNeedsReviewCount() {
    getNeedsReviewCount().then((count) {
      if (!_needsReviewCountController.isClosed) {
        _needsReviewCountController.add(count);
      }
    });
    return _needsReviewCountController.stream;
  }

  void _notifyListeners() {
    getNeedsReview().then((transactions) {
      if (!_needsReviewController.isClosed) {
        _needsReviewController.add(transactions);
      }
    });
    getNeedsReviewCount().then((count) {
      if (!_needsReviewCountController.isClosed) {
        _needsReviewCountController.add(count);
      }
    });
  }

  void dispose() {
    _needsReviewController.close();
    _needsReviewCountController.close();
  }
}
