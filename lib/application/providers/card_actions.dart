import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/entities/card.dart';
import '../../domain/enums/card_kind.dart';
import '../../domain/value_objects/entity_id.dart';
import 'repository_providers.dart';

/// Every card on record.
///
/// Read as a flat list and grouped by account where it is displayed, rather
/// than offered per-account: a screen showing several accounts would otherwise
/// open one query per row.
final cardsProvider = FutureProvider<List<Card>>((ref) async {
  return ref.watch(cardRepositoryProvider).getAll();
});

/// Write operations on cards.
///
/// Separate from `AccountActions` because a card is not an account and the two
/// invalidate different things. Creating a card moves no money — it records
/// that four digits mean an account that already exists — so nothing derived
/// from transactions needs recomputing afterwards.
class CardActions {
  final Ref _ref;

  CardActions(this._ref);

  /// Records a card that spends from [accountId].
  ///
  /// There is no balance parameter, and that is the point rather than an
  /// omission: a card holds no money — see [Card]. A debit card's purchases
  /// come out of [accountId], which is where the money actually is, and giving
  /// the card its own figure would put one purchase in two places and leave
  /// the two free to disagree.
  ///
  /// [last4] is optional and is not checked for uniqueness, because it is not
  /// unique: two cards ending in the same four digits is an ordinary thing to
  /// hold, and `MessageIngestionService` treats a message matching both as an
  /// unanswered question rather than picking one. Rejecting the duplicate here
  /// would forbid a state the rest of the app is built to handle.
  Future<Card> create({
    required AccountId accountId,
    required String nickname,
    String? last4,
    required CardKind kind,
  }) async {
    final digits = last4?.trim();
    final card = await _ref.read(cardRepositoryProvider).create(
          Card.create(
            accountId: accountId,
            nickname: nickname.trim(),
            last4: digits == null || digits.isEmpty ? null : digits,
            kind: kind,
          ),
        );

    _ref.invalidate(cardsProvider);
    return card;
  }

  /// Rewrites [card] with the values given.
  ///
  /// Correcting [last4] is the reason this exists. A mistyped suffix is not
  /// cosmetic: `MessageIngestionService._resolveAccount` matches on it, so four
  /// wrong digits route an imported message to the wrong account silently, and
  /// until now correcting them meant opening the database.
  ///
  /// [accountId] is here because a card genuinely moves - a bank reissues one
  /// against a different account - and nothing derived needs correcting
  /// afterwards, since a card holds no balance.
  ///
  /// Builds the row rather than calling [Card.copyWith], and that is
  /// deliberate: `copyWith` reads a null [last4] as "leave it alone", which is
  /// the right default for a partial update and the wrong one here, where a
  /// blank field is the user saying they do not know the digits. Through
  /// `copyWith` a wrong suffix could be corrected but never removed.
  ///
  /// [kind] and `createdAt` are carried across untouched. Neither is on the
  /// form: the kind is decided by whichever form recorded the card, and a
  /// creation stamp is a fact about the past.
  Future<Card> update(
    Card card, {
    required AccountId accountId,
    required String nickname,
    String? last4,
  }) async {
    final digits = last4?.trim();
    final updated = Card(
      id: card.id,
      accountId: accountId,
      nickname: nickname.trim(),
      last4: digits == null || digits.isEmpty ? null : digits,
      kind: card.kind,
      createdAt: card.createdAt,
    );

    final saved = await _ref.read(cardRepositoryProvider).update(updated);
    _ref.invalidate(cardsProvider);
    return saved;
  }

  /// Removes the card with [id].
  ///
  /// Takes nothing with it. Transactions reference accounts, never cards, and
  /// a card holds no balance, so there is no figure to recompute and no account
  /// to touch - only `cardsProvider` goes stale. Messages that used to resolve
  /// through these digits fall through to the remaining steps of
  /// `MessageIngestionService._resolveAccount`, and are flagged for review if
  /// none of them answers.
  ///
  /// A suffix shared with another card is not a reason to refuse: `cards.last4`
  /// carries no uniqueness constraint and must not - see
  /// `CardRepository.findByLast4` - so a sibling ending in the same four digits
  /// is a legitimate row, not a conflict to resolve here.
  Future<void> delete(CardId id) async {
    await _ref.read(cardRepositoryProvider).delete(id);
    _ref.invalidate(cardsProvider);
  }
}

/// Provider for card write operations.
final cardActionsProvider = Provider<CardActions>(CardActions.new);
