import 'dart:async';

import 'package:sqflite_sqlcipher/sqflite.dart';

import '../../domain/entities/merchant_rule.dart';
import '../../domain/repositories/merchant_rule_repository.dart';
import '../../domain/value_objects/entity_id.dart';
import '../datasources/database_provider.dart';

/// SQLite-backed implementation of [MerchantRuleRepository].
///
/// Rules were previously held in memory, so every categorization the user
/// taught the app was forgotten on restart. They now persist in the
/// `merchant_rules` table, which has existed in the schema since v1.
class MerchantRuleRepositoryImpl implements MerchantRuleRepository {
  final DatabaseProvider _databaseProvider;
  final _controller = StreamController<List<MerchantRule>>.broadcast();

  MerchantRuleRepositoryImpl({required DatabaseProvider databaseProvider})
      : _databaseProvider = databaseProvider;

  Future<Database> get _db => _databaseProvider.database;

  @override
  Future<List<MerchantRule>> getActive() async {
    final db = await _db;
    final rows = await db.query(
      'merchant_rules',
      where: 'is_active = ?',
      whereArgs: [1],
      orderBy: 'confidence DESC, usage_count DESC',
    );
    return rows.map(_fromRow).toList();
  }

  @override
  Future<MerchantRule?> getById(MerchantRuleId id) async {
    final db = await _db;
    final rows = await db.query(
      'merchant_rules',
      where: 'id = ?',
      whereArgs: [id.value],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return _fromRow(rows.first);
  }

  @override
  Future<List<MerchantRule>> findMatching(String merchantName) async {
    final normalized = merchantName.toLowerCase().trim();
    if (normalized.isEmpty) return const [];

    // Matching is a containment test on the stored pattern, which SQL cannot
    // express against the *input*, so the active rules are filtered in Dart.
    final active = await getActive();
    return active
        .where((rule) => normalized.contains(rule.merchantPattern))
        .toList();
  }

  @override
  Future<MerchantRule> create(MerchantRule rule) async {
    final db = await _db;
    await db.insert(
      'merchant_rules',
      _toRow(rule),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    _notify();
    return rule;
  }

  @override
  Future<MerchantRule> update(MerchantRule rule) async {
    final db = await _db;
    final changed = await db.update(
      'merchant_rules',
      _toRow(rule),
      where: 'id = ?',
      whereArgs: [rule.id.value],
    );

    // Keep update() total: a rule that isn't stored yet is inserted, matching
    // the previous in-memory behaviour callers rely on.
    if (changed == 0) {
      await db.insert('merchant_rules', _toRow(rule));
    }

    _notify();
    return rule;
  }

  @override
  Future<MerchantRule> recordUsage(MerchantRuleId id) async {
    final rule = await getById(id);
    if (rule == null) throw StateError('Merchant rule not found: ${id.value}');
    return update(rule.recordUsage());
  }

  @override
  Future<MerchantRule> recordConfirmation(MerchantRuleId id) async {
    final rule = await getById(id);
    if (rule == null) throw StateError('Merchant rule not found: ${id.value}');
    return update(rule.recordConfirmation());
  }

  @override
  Future<void> deactivate(MerchantRuleId id) async {
    final db = await _db;
    await db.update(
      'merchant_rules',
      {'is_active': 0},
      where: 'id = ?',
      whereArgs: [id.value],
    );
    _notify();
  }

  @override
  Future<void> delete(MerchantRuleId id) async {
    final db = await _db;
    await db.delete(
      'merchant_rules',
      where: 'id = ?',
      whereArgs: [id.value],
    );
    _notify();
  }

  @override
  Stream<List<MerchantRule>> watchActive() {
    _notify();
    return _controller.stream;
  }

  void _notify() {
    getActive().then((rules) {
      if (!_controller.isClosed) _controller.add(rules);
    });
  }

  Map<String, Object?> _toRow(MerchantRule rule) => {
        'id': rule.id.value,
        'merchant_pattern': rule.merchantPattern,
        'envelope_id': rule.envelopeId.value,
        'source': rule.source.name,
        'confidence': rule.confidence,
        'usage_count': rule.usageCount,
        'confirmation_count': rule.confirmationCount,
        'is_active': rule.isActive ? 1 : 0,
        'created_at': rule.createdAt.toIso8601String(),
        'last_used_at': rule.lastUsedAt?.toIso8601String(),
      };

  MerchantRule _fromRow(Map<String, Object?> row) {
    final lastUsedAt = row['last_used_at'] as String?;

    return MerchantRule(
      id: MerchantRuleId(row['id'] as String),
      merchantPattern: row['merchant_pattern'] as String,
      envelopeId: EnvelopeId(row['envelope_id'] as String),
      source: MerchantRuleSource.values.firstWhere(
        (value) => value.name == row['source'],
        orElse: () => MerchantRuleSource.userDefined,
      ),
      confidence: (row['confidence'] as num).toDouble(),
      usageCount: (row['usage_count'] as num).toInt(),
      confirmationCount: (row['confirmation_count'] as num).toInt(),
      isActive: (row['is_active'] as num) == 1,
      createdAt: DateTime.parse(row['created_at'] as String),
      lastUsedAt: lastUsedAt == null ? null : DateTime.parse(lastUsedAt),
    );
  }
}
