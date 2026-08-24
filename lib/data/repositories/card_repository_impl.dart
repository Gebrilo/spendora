import 'package:sqflite_sqlcipher/sqflite.dart';

import '../../domain/entities/card.dart';
import '../../domain/repositories/card_repository.dart';
import '../../domain/value_objects/entity_id.dart';
import '../datasources/database_provider.dart';
import '../models/card_model.dart';

/// SQLite implementation of CardRepository.
///
/// No stream controllers, unlike `AccountRepositoryImpl`. That class broadcasts
/// because an account's balance is rewritten behind the user's back by every
/// import; a card row changes only when the user edits it, so there is nothing
/// for a listener to hear that its own action did not cause.
class CardRepositoryImpl implements CardRepository {
  final DatabaseProvider _databaseProvider;

  CardRepositoryImpl({DatabaseProvider? databaseProvider})
      : _databaseProvider = databaseProvider ?? DatabaseProvider.instance;

  Future<Database> get _db => _databaseProvider.database;

  @override
  Future<List<Card>> getAll() async {
    final db = await _db;
    final maps = await db.query('cards', orderBy: 'created_at ASC');
    return _entities(maps);
  }

  @override
  Future<List<Card>> getByAccount(AccountId accountId) async {
    final db = await _db;
    final maps = await db.query(
      'cards',
      where: 'account_id = ?',
      whereArgs: [accountId.value],
      orderBy: 'created_at ASC',
    );
    return _entities(maps);
  }

  @override
  Future<List<Card>> findByLast4(String last4) async {
    final db = await _db;
    // No `limit: 1`, and that omission is the whole contract - see
    // [CardRepository.findByLast4]. Two cards may end in the same four digits,
    // and truncating here would hand the caller a confident wrong answer with
    // the evidence of the ambiguity already thrown away.
    final maps = await db.query(
      'cards',
      where: 'last4 = ?',
      whereArgs: [last4],
      orderBy: 'created_at ASC',
    );
    return _entities(maps);
  }

  @override
  Future<Card?> getById(CardId id) async {
    final db = await _db;
    final maps = await db.query(
      'cards',
      where: 'id = ?',
      whereArgs: [id.value],
      limit: 1,
    );
    if (maps.isEmpty) return null;
    return CardModel.fromMap(maps.first).toEntity();
  }

  @override
  Future<Card> create(Card card) async {
    final db = await _db;
    await db.insert('cards', CardModel.fromEntity(card).toMap());
    return card;
  }

  @override
  Future<Card> update(Card card) async {
    final db = await _db;
    await db.update(
      'cards',
      CardModel.fromEntity(card).toMap(),
      where: 'id = ?',
      whereArgs: [card.id.value],
    );
    return card;
  }

  @override
  Future<void> delete(CardId id) async {
    final db = await _db;
    await db.delete('cards', where: 'id = ?', whereArgs: [id.value]);
  }

  /// Rows this build can read, in the order the query returned them.
  ///
  /// A row whose `kind` names no `CardKind` maps to null and is dropped rather
  /// than defaulted - see `CardModel.toEntity` for why a card is the one row
  /// where guessing is worse than losing.
  List<Card> _entities(List<Map<String, Object?>> maps) {
    return maps
        .map((m) => CardModel.fromMap(m).toEntity())
        .whereType<Card>()
        .toList();
  }
}
