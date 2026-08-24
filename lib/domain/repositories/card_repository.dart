import '../entities/card.dart';
import '../value_objects/entity_id.dart';

/// Repository interface for Card persistence.
///
/// A card holds no balance, so unlike `AccountRepository` there is nothing here
/// that writes a derived figure and no reconciliation to keep honest. Every
/// method is either a lookup or a plain row write.
abstract class CardRepository {
  /// Retrieves every card, newest last.
  Future<List<Card>> getAll();

  /// Retrieves the cards linked to one account.
  Future<List<Card>> getByAccount(AccountId accountId);

  /// Every card ending in [last4].
  ///
  /// Returns a list, and returning more than one is a state callers must
  /// handle rather than an error. `cards.last4` carries no uniqueness
  /// constraint and must not - see `cardsLast4Index` - because a user holding a
  /// debit card and a credit card that both end 1234 is an ordinary thing to
  /// hold, and across two banks the collision is roughly 1-in-10,000 per pair.
  ///
  /// So this deliberately does not offer a `findOneByLast4`. A convenience that
  /// returned the first row would put the decision in the wrong place: the
  /// caller that matters, `MessageIngestionService._resolveAccount`, must treat
  /// two matches as an unanswered question and flag the message for review, and
  /// it cannot do that if the ambiguity has already been discarded here.
  ///
  /// A card whose stored `kind` this build cannot read is absent from the
  /// result - see `CardModel.toEntity`.
  Future<List<Card>> findByLast4(String last4);

  /// Retrieves a card by ID.
  Future<Card?> getById(CardId id);

  /// Creates a new card.
  Future<Card> create(Card card);

  /// Updates an existing card.
  Future<Card> update(Card card);

  /// Deletes a card.
  ///
  /// Takes nothing with it: transactions reference accounts, never cards, so
  /// removing a card removes only the mapping from four digits to an account.
  /// Messages that used to resolve through it fall through to the remaining
  /// steps, and are flagged rather than guessed if none of them answers.
  Future<void> delete(CardId id);
}
