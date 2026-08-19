/// How envelope balances roll over between budget periods.
enum RolloverMode {
  /// No rollover - envelope resets to zero each period
  none('No Rollover', 'Unspent money does not carry over'),

  /// Only positive balances roll over
  positiveOnly('Positive Only', 'Unspent money carries over, overspending resets'),

  /// All balances roll over (including negative)
  all('Full Rollover', 'All remaining balance carries over');

  const RolloverMode(this.displayName, this.description);

  /// Human-readable name for display
  final String displayName;

  /// Description explaining the behavior
  final String description;
}
