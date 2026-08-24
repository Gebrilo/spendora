import 'package:equatable/equatable.dart';

import '../enums/card_kind.dart';
import '../value_objects/entity_id.dart';

/// A physical or virtual card that spends from an [Account].
///
/// ## A card is not an account
///
/// It holds no balance, and deliberately has no field for one. It exists to
/// answer two questions: "which account did this SMS touch?" and "what do we
/// call that account on screen?". A debit card's [accountId] is its current
/// account, so a debit purchase reduces *that account* - the card is not a
/// second pool of money sitting beside it. A credit card's [accountId] is the
/// liability account the debt accrues on.
///
/// Giving a card a balance is the mistake this whole model exists to avoid: it
/// would put one purchase in two places and leave the two free to disagree.
///
/// ## Why [last4] is nullable and not unique
///
/// A user can record a card they have never had an SMS from, or one whose bank
/// masks the digits differently; making the field required would force them to
/// invent something. And two cards may genuinely end in the same four digits -
/// see `cardsLast4Index`. Resolution therefore treats a suffix that matches two
/// cards as an *unanswered* question rather than picking one; see
/// `MessageIngestionService._resolveAccount`.
///
/// ## Deliberately absent from `entities.dart`
///
/// `Card` collides with Flutter's `material.Card`, so exporting it from that
/// barrel would make any widget file importing both fail to compile on a name
/// it never asked for. Nothing imports the barrel today, so the export would
/// buy nothing and cost that. Import this library directly.
class Card extends Equatable {
  /// Unique identifier.
  final CardId id;

  /// The account this card spends from. `cards.account_id` is
  /// `ON DELETE CASCADE`, so deleting an account takes its cards with it -
  /// correctly: a card that spends from nothing is not a card.
  final AccountId accountId;

  /// What the user calls this card, e.g. "Travel Visa".
  ///
  /// `NOT NULL` in the schema and required here, because the second reason
  /// cards exist is to *name* the account on screen; a nameless card would
  /// serve only the first.
  final String nickname;

  /// Last four digits as the bank quotes them, or null when unknown.
  ///
  /// See the class doc: absent and ambiguous are both ordinary states.
  final String? last4;

  /// Whether this card spends the account's money or borrows against a limit.
  final CardKind kind;

  /// When the card was recorded. There is no `updated_at` column, so there is
  /// no field for one - a card carries no derived figure that could go stale.
  final DateTime createdAt;

  const Card({
    required this.id,
    required this.accountId,
    required this.nickname,
    this.last4,
    required this.kind,
    required this.createdAt,
  });

  /// Creates a new card with a generated id, stamped now.
  factory Card.create({
    required AccountId accountId,
    required String nickname,
    String? last4,
    required CardKind kind,
  }) {
    return Card(
      id: CardId.generate(),
      accountId: accountId,
      nickname: nickname,
      last4: last4,
      kind: kind,
      createdAt: DateTime.now(),
    );
  }

  /// Short display for lists, e.g. "Travel Visa •••• 1234".
  ///
  /// Falls back to the nickname alone rather than printing an empty mask, so a
  /// card recorded without digits reads as itself instead of as a card whose
  /// number failed to load.
  String get displayName {
    final digits = last4;
    if (digits == null || digits.isEmpty) return nickname;
    return '$nickname •••• $digits';
  }

  /// Creates a copy with updated fields.
  ///
  /// [accountId] is present because a card genuinely moves - a bank reissues
  /// one against a different account - and there is nothing derived from the
  /// old link to correct afterwards, since a card holds no balance.
  Card copyWith({
    AccountId? accountId,
    String? nickname,
    String? last4,
    CardKind? kind,
  }) {
    return Card(
      id: id,
      accountId: accountId ?? this.accountId,
      nickname: nickname ?? this.nickname,
      last4: last4 ?? this.last4,
      kind: kind ?? this.kind,
      createdAt: createdAt,
    );
  }

  @override
  List<Object?> get props => [id, accountId, nickname, last4, kind, createdAt];
}
