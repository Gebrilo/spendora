/// Whether a card spends the account's own money or borrows against a limit.
///
/// Not a second copy of `AccountClass`, and the difference is what makes the
/// enum worth having. A card's *account* is what holds the money or the debt;
/// this says which of the two the card draws on, which is the fact an imported
/// SMS can be matched against. A debit card ending 1234 and a credit card
/// ending 1234 point at different accounts, and "your card ending 1234 was
/// charged, available limit ..." is only a statement about one of them.
///
/// The two normally agree - a debit card hangs off an asset account, a credit
/// card off a liability - but they are recorded separately because they are
/// separately editable, and a user who has filed an account unusually (a bank
/// account tracking a loan, say) has not thereby said anything about their
/// cards.
enum CardKind {
  /// Spends the linked account's balance. The purchase reduces that account;
  /// the card is not a second pool of money.
  debit('debit'),

  /// Borrows against the linked liability account's limit.
  credit('credit');

  const CardKind(this.wireName);

  /// Stored in `cards.kind`. Kept separate from [name] for the reason
  /// `AccountClass.wireName` is: renaming the Dart constant must not orphan
  /// every existing row.
  final String wireName;

  /// The kind stored under [wireName], or null if it names none.
  ///
  /// Nullable rather than total, and refusing to guess is the point - the same
  /// argument `AccountClass.tryFromWireName` makes. `cards.kind` is read
  /// straight out of SQLite, where a hand-edited or newer-build value can turn
  /// up, and silently reading an unknown kind as [debit] would file a credit
  /// card's spending against a current account. That is precisely the bug the
  /// `cards` table exists to prevent.
  static CardKind? tryFromWireName(String? wireName) {
    for (final value in values) {
      if (value.wireName == wireName) return value;
    }
    return null;
  }

  /// Whether this card borrows rather than spends money already held.
  bool get isCredit => this == CardKind.credit;
}
