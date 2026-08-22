import 'dart:async';

import 'package:sqflite_sqlcipher/sqflite.dart';

import '../../domain/entities/budget_period.dart';
import '../../domain/repositories/budget_period_repository.dart';
import '../../domain/value_objects/entity_id.dart';
import '../datasources/database_provider.dart';
import '../models/budget_period_model.dart';

/// SQLite implementation of BudgetPeriodRepository.
class BudgetPeriodRepositoryImpl implements BudgetPeriodRepository {
  final DatabaseProvider _databaseProvider;

  final _periodsController = StreamController<List<BudgetPeriod>>.broadcast();
  final _currentController = StreamController<BudgetPeriod>.broadcast();

  BudgetPeriodRepositoryImpl({DatabaseProvider? databaseProvider})
      : _databaseProvider = databaseProvider ?? DatabaseProvider.instance;

  Future<Database> get _db => _databaseProvider.database;

  @override
  Future<List<BudgetPeriod>> getAll() async {
    final db = await _db;
    final maps = await db.query(
      'budget_periods',
      orderBy: 'start_date DESC',
    );
    return maps.map((m) => BudgetPeriodModel.fromMap(m).toEntity()).toList();
  }

  @override
  Future<BudgetPeriod> getCurrent({int firstDayOfMonth = 1}) async {
    final db = await _db;
    final maps = await db.query(
      'budget_periods',
      where: 'is_current = ?',
      whereArgs: [1],
      limit: 1,
    );

    if (maps.isNotEmpty) {
      return BudgetPeriodModel.fromMap(maps.first).toEntity();
    }

    // Create the period containing today, on the caller's cycle day. Not
    // BudgetPeriod.forMonth: with a cycle day past the 1st, the period holding
    // today usually began in the previous calendar month.
    final currentPeriod = BudgetPeriod.current(firstDayOfMonth: firstDayOfMonth);
    return create(currentPeriod);
  }

  @override
  Future<BudgetPeriod?> getById(BudgetPeriodId id) async {
    final db = await _db;
    final maps = await db.query(
      'budget_periods',
      where: 'id = ?',
      whereArgs: [id.value],
      limit: 1,
    );
    if (maps.isEmpty) return null;
    return BudgetPeriodModel.fromMap(maps.first).toEntity();
  }

  @override
  Future<BudgetPeriod?> getByDate(DateTime date) async {
    final db = await _db;
    final dateStr = DateTime(date.year, date.month, date.day).toIso8601String();
    final maps = await db.query(
      'budget_periods',
      where: 'start_date <= ? AND end_date >= ?',
      whereArgs: [dateStr, dateStr],
      limit: 1,
    );
    if (maps.isEmpty) return null;
    return BudgetPeriodModel.fromMap(maps.first).toEntity();
  }

  @override
  Future<BudgetPeriod> create(BudgetPeriod period) async {
    final db = await _db;

    await db.transaction((txn) async {
      // If this is the current period, unset any existing current
      if (period.isCurrent) {
        await txn.update(
          'budget_periods',
          {'is_current': 0},
          where: 'is_current = ?',
          whereArgs: [1],
        );
      }

      final model = BudgetPeriodModel.fromEntity(period);
      await txn.insert('budget_periods', model.toMap());
    });

    _notifyListeners();
    return period;
  }

  @override
  Future<BudgetPeriod> createNext({int firstDayOfMonth = 1}) async {
    final current = await getCurrent(firstDayOfMonth: firstDayOfMonth);
    // Derived from the current period rather than from endDate + 1 day, so a
    // cycle day clamped by a short month returns to its real day afterwards.
    return create(current.next(firstDayOfMonth: firstDayOfMonth));
  }

  @override
  Future<void> setCurrent(BudgetPeriodId id) async {
    final db = await _db;

    await db.transaction((txn) async {
      // Unset current on all periods
      await txn.update(
        'budget_periods',
        {'is_current': 0},
      );

      // Set the specified period as current
      await txn.update(
        'budget_periods',
        {'is_current': 1},
        where: 'id = ?',
        whereArgs: [id.value],
      );
    });

    _notifyListeners();
  }

  @override
  Stream<List<BudgetPeriod>> watchAll() {
    getAll().then((periods) {
      if (!_periodsController.isClosed) {
        _periodsController.add(periods);
      }
    });
    return _periodsController.stream;
  }

  @override
  Stream<BudgetPeriod> watchCurrent() {
    getCurrent().then((period) {
      if (!_currentController.isClosed) {
        _currentController.add(period);
      }
    });
    return _currentController.stream;
  }

  void _notifyListeners() {
    getAll().then((periods) {
      if (!_periodsController.isClosed) {
        _periodsController.add(periods);
      }
    });
    getCurrent().then((period) {
      if (!_currentController.isClosed) {
        _currentController.add(period);
      }
    });
  }

  void dispose() {
    _periodsController.close();
    _currentController.close();
  }
}
