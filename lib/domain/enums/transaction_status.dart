/// Status of a transaction in the system.
enum TransactionStatus {
  /// Transaction is confirmed and affects balances
  confirmed('Confirmed', 'check_circle'),

  /// Transaction needs user review before confirmation
  needsReview('Needs Review', 'pending'),

  /// Transaction was ignored by user
  ignored('Ignored', 'cancel');

  const TransactionStatus(this.displayName, this.iconName);

  /// Human-readable name for display
  final String displayName;

  /// Material icon name
  final String iconName;

  /// Whether this transaction affects account/envelope balances
  bool get affectsBalances => this == confirmed;

  /// Whether this transaction appears in the review inbox
  bool get needsAttention => this == needsReview;
}
