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
}

/// Provider for card write operations.
final cardActionsProvider = Provider<CardActions>(CardActions.new);
