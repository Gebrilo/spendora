/// The words the app uses for a transaction that is not finished yet.
///
/// These three states used to be spelled differently in every layer -
/// "Unknown", "Uncategorized" and "Uncategorized (review later)" all appeared
/// for what the user experiences as one situation - so an SMS import read as
/// belonging to a category literally called "Unknown". They live together here
/// because the guarantee wanted is *sameness across screens*, which no single
/// screen can enforce on its own.
///
/// [unknownMerchant] and [uncategorizedEnvelope] are deliberately not merged:
/// "we could not read who you paid" and "we could not decide which envelope
/// this belongs to" are independent facts, and a message can carry either one
/// without the other.
class TransactionLabels {
  const TransactionLabels._();

  /// Stands in for a merchant the message did not name.
  ///
  /// Qualified with the noun rather than a bare "Unknown" so it cannot be
  /// mistaken for a category when it appears in a list of them.
  static const String unknownMerchant = 'Unknown merchant';

  /// Stands in for spending that has no envelope.
  ///
  /// This is a *bucket*, not an envelope the user owns: nothing named this
  /// exists in the database, so it never appears where an envelope is being
  /// picked as a destination.
  static const String uncategorizedEnvelope = 'Uncategorized';

  /// Marks a transaction that is waiting in the review inbox.
  ///
  /// Phrased as the pending action rather than as a category, because the
  /// honest thing to tell the user about an import the engine could not place
  /// is what they have to do about it. Matches the "Needs Review" inbox title
  /// so the badge and the screen it leads to read as the same thing.
  static const String needsReview = 'Needs review';
}
