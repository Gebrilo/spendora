import '../../domain/entities/card.dart';
import '../../domain/enums/card_kind.dart';
import '../../domain/value_objects/entity_id.dart';

/// Database model for the Card entity.
class CardModel {
  final String id;
  final String accountId;
  final String nickname;

  /// Mirrors `cards.last4`, nullable in both. See [Card.last4].
  final String? last4;

  /// Mirrors `cards.kind`, which is `NOT NULL` - but this field is nullable
  /// anyway, for the reason `AccountModel.accountClass` is: a map assembled in
  /// a test, or a row from a database whose v8 migration has not run, has no
  /// value here, and null is what [toEntity] needs in order to refuse rather
  /// than guess.
  final String? kind;

  final String createdAt;

  const CardModel({
    required this.id,
    required this.accountId,
    required this.nickname,
    this.last4,
    this.kind,
    required this.createdAt,
  });

  /// Creates from database map.
  factory CardModel.fromMap(Map<String, dynamic> map) {
    return CardModel(
      id: map['id'] as String,
      accountId: map['account_id'] as String,
      nickname: map['nickname'] as String,
      last4: map['last4'] as String?,
      kind: map['kind'] as String?,
      createdAt: map['created_at'] as String,
    );
  }

  /// Creates from domain entity.
  factory CardModel.fromEntity(Card entity) {
    return CardModel(
      id: entity.id.value,
      accountId: entity.accountId.value,
      nickname: entity.nickname,
      last4: entity.last4,
      kind: entity.kind.wireName,
      createdAt: entity.createdAt.toIso8601String(),
    );
  }

  /// Converts to database map.
  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'account_id': accountId,
      'nickname': nickname,
      'last4': last4,
      'kind': kind,
      'created_at': createdAt,
    };
  }

  /// Converts to domain entity, or null if [kind] names no [CardKind].
  ///
  /// Nullable where `AccountModel.toEntity` is total, and the asymmetry is the
  /// point. An account with an unreadable class still has a name, a balance and
  /// a history to show, so falling back to its type's default is better than
  /// dropping it. A card is *only* a mapping from four digits to an account,
  /// and half of that mapping is the kind: a row whose kind cannot be read
  /// cannot say whether "your card ending 1234 was charged" meant the current
  /// account or the credit card. Defaulting it to [CardKind.debit] would file
  /// credit-card spending against a current account - the exact bug the `cards`
  /// table exists to prevent, reintroduced silently at the persistence
  /// boundary.
  ///
  /// So an unreadable row is dropped from the repository's results, which makes
  /// it invisible to resolution, which makes the message fall through to being
  /// flagged for review. A question the user answers, rather than one the app
  /// answers wrongly.
  Card? toEntity() {
    final kindEnum = CardKind.tryFromWireName(kind);
    if (kindEnum == null) return null;
    return Card(
      id: CardId(id),
      accountId: AccountId(accountId),
      nickname: nickname,
      last4: last4,
      kind: kindEnum,
      createdAt: DateTime.parse(createdAt),
    );
  }
}
