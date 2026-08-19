import 'dart:async';

import 'package:sqflite_sqlcipher/sqflite.dart';

import '../../domain/entities/envelope.dart';
import '../../domain/repositories/envelope_repository.dart';
import '../../domain/value_objects/entity_id.dart';
import '../../domain/value_objects/money.dart';
import '../datasources/database_provider.dart';
import '../models/envelope_model.dart';

/// SQLite implementation of EnvelopeRepository.
class EnvelopeRepositoryImpl implements EnvelopeRepository {
  final DatabaseProvider _databaseProvider;

  final _envelopesController = StreamController<List<Envelope>>.broadcast();

  EnvelopeRepositoryImpl({DatabaseProvider? databaseProvider})
      : _databaseProvider = databaseProvider ?? DatabaseProvider.instance;

  Future<Database> get _db => _databaseProvider.database;

  @override
  Future<List<Envelope>> getByBudgetPeriod(BudgetPeriodId periodId) async {
    final db = await _db;
    final maps = await db.query(
      'envelopes',
      where: 'budget_period_id = ?',
      whereArgs: [periodId.value],
      orderBy: 'display_order ASC, created_at ASC',
    );
    return maps.map((m) => EnvelopeModel.fromMap(m).toEntity()).toList();
  }

  @override
  Future<List<Envelope>> getActiveByBudgetPeriod(BudgetPeriodId periodId) async {
    final db = await _db;
    final maps = await db.query(
      'envelopes',
      where: 'budget_period_id = ? AND is_archived = ?',
      whereArgs: [periodId.value, 0],
      orderBy: 'display_order ASC, created_at ASC',
    );
    return maps.map((m) => EnvelopeModel.fromMap(m).toEntity()).toList();
  }

  @override
  Future<Envelope?> getById(EnvelopeId id) async {
    final db = await _db;
    final maps = await db.query(
      'envelopes',
      where: 'id = ?',
      whereArgs: [id.value],
      limit: 1,
    );
    if (maps.isEmpty) return null;
    return EnvelopeModel.fromMap(maps.first).toEntity();
  }

  @override
  Future<Envelope> create(Envelope envelope) async {
    final db = await _db;
    final model = EnvelopeModel.fromEntity(envelope);
    await db.insert('envelopes', model.toMap());
    _notifyListeners(envelope.budgetPeriodId);
    return envelope;
  }

  @override
  Future<Envelope> update(Envelope envelope) async {
    final db = await _db;
    final model = EnvelopeModel.fromEntity(envelope);
    await db.update(
      'envelopes',
      model.toMap(),
      where: 'id = ?',
      whereArgs: [envelope.id.value],
    );
    _notifyListeners(envelope.budgetPeriodId);
    return envelope;
  }

  @override
  Future<void> archive(EnvelopeId id) async {
    final envelope = await getById(id);
    if (envelope == null) return;

    final db = await _db;
    await db.update(
      'envelopes',
      {
        'is_archived': 1,
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [id.value],
    );
    _notifyListeners(envelope.budgetPeriodId);
  }

  @override
  Future<void> unarchive(EnvelopeId id) async {
    final envelope = await getById(id);
    if (envelope == null) return;

    final db = await _db;
    await db.update(
      'envelopes',
      {
        'is_archived': 0,
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [id.value],
    );
    _notifyListeners(envelope.budgetPeriodId);
  }

  @override
  Future<void> delete(EnvelopeId id) async {
    final envelope = await getById(id);
    if (envelope == null) return;

    final db = await _db;
    await db.delete(
      'envelopes',
      where: 'id = ?',
      whereArgs: [id.value],
    );
    _notifyListeners(envelope.budgetPeriodId);
  }

  @override
  Future<void> reorder(List<EnvelopeId> orderedIds) async {
    if (orderedIds.isEmpty) return;

    final db = await _db;
    BudgetPeriodId? periodId;

    await db.transaction((txn) async {
      for (var i = 0; i < orderedIds.length; i++) {
        await txn.update(
          'envelopes',
          {'display_order': i, 'updated_at': DateTime.now().toIso8601String()},
          where: 'id = ?',
          whereArgs: [orderedIds[i].value],
        );
      }
    });

    // Get period ID for notification
    final envelope = await getById(orderedIds.first);
    if (envelope != null) {
      _notifyListeners(envelope.budgetPeriodId);
    }
  }

  @override
  Future<void> updateSpentAmount(EnvelopeId id, Money amount) async {
    final envelope = await getById(id);
    if (envelope == null) return;

    final db = await _db;
    await db.update(
      'envelopes',
      {
        'spent_amount_minor': amount.minorUnits,
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [id.value],
    );
    _notifyListeners(envelope.budgetPeriodId);
  }

  @override
  Future<void> transferMoney({
    required EnvelopeId fromId,
    required EnvelopeId toId,
    required Money amount,
  }) async {
    final fromEnvelope = await getById(fromId);
    final toEnvelope = await getById(toId);

    if (fromEnvelope == null || toEnvelope == null) {
      throw StateError('One or both envelopes not found');
    }

    final db = await _db;
    await db.transaction((txn) async {
      // Decrease from envelope
      await txn.update(
        'envelopes',
        {
          'allocated_amount_minor':
              fromEnvelope.allocatedAmount.minorUnits - amount.minorUnits,
          'updated_at': DateTime.now().toIso8601String(),
        },
        where: 'id = ?',
        whereArgs: [fromId.value],
      );

      // Increase to envelope
      await txn.update(
        'envelopes',
        {
          'allocated_amount_minor':
              toEnvelope.allocatedAmount.minorUnits + amount.minorUnits,
          'updated_at': DateTime.now().toIso8601String(),
        },
        where: 'id = ?',
        whereArgs: [toId.value],
      );
    });

    _notifyListeners(fromEnvelope.budgetPeriodId);
  }

  @override
  Future<int> getAlertLevel(EnvelopeId id) async {
    final db = await _db;
    final rows = await db.query(
      'envelopes',
      columns: ['last_alert_level'],
      where: 'id = ?',
      whereArgs: [id.value],
      limit: 1,
    );
    if (rows.isEmpty) return 0;
    return (rows.first['last_alert_level'] as num?)?.toInt() ?? 0;
  }

  /// Writes the bookkeeping column and nothing else.
  ///
  /// Two deliberate departures from every other mutator in this class: it
  /// does not bump `updated_at`, because announcing a notification is not a
  /// user edit of the envelope; and it does not call [_notifyListeners],
  /// because the level is absent from [Envelope], so a push would emit a
  /// list with identical content plus a redundant full-table query. (Dart
  /// list equality is identity-based, so subscribers would not dedupe it.)
  /// Please do not "restore consistency" by adding either one.
  @override
  Future<void> setAlertLevel(EnvelopeId id, int level) async {
    final db = await _db;
    await db.update(
      'envelopes',
      {'last_alert_level': level},
      where: 'id = ?',
      whereArgs: [id.value],
    );
  }

  @override
  Stream<List<Envelope>> watchByBudgetPeriod(BudgetPeriodId periodId) {
    getByBudgetPeriod(periodId).then((envelopes) {
      if (!_envelopesController.isClosed) {
        _envelopesController.add(envelopes);
      }
    });
    return _envelopesController.stream;
  }

  @override
  Stream<List<Envelope>> watchActiveByBudgetPeriod(BudgetPeriodId periodId) {
    getActiveByBudgetPeriod(periodId).then((envelopes) {
      if (!_envelopesController.isClosed) {
        _envelopesController.add(envelopes);
      }
    });
    return _envelopesController.stream;
  }

  void _notifyListeners(BudgetPeriodId periodId) {
    getByBudgetPeriod(periodId).then((envelopes) {
      if (!_envelopesController.isClosed) {
        _envelopesController.add(envelopes);
      }
    });
  }

  void dispose() {
    _envelopesController.close();
  }
}
