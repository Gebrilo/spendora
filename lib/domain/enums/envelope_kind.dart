/// What an envelope is *for*, which decides how its progress is read.
///
/// The two kinds run in opposite directions and that difference is the whole
/// reason this enum exists:
///
/// * [spending] — money is allocated up front and drawn down. Progress is
///   consumption, so reaching 100% is bad and raises
///   `BudgetAlertLevel.overspent`.
/// * [savings] — money is put *in* and stays there until it is needed.
///   Progress is accumulation towards `Envelope.targetAmount`, so reaching
///   100% is the goal being met.
///
/// Because "full" means the opposite thing for each, a savings envelope must
/// never be measured against the spending thresholds: telling someone they
/// have *overspent* their holiday fund by saving into it is the single worst
/// thing this feature could do. [usesSpendingAlerts] is the flag that stops
/// it, and `evaluateBudgetAlert` is where it is enforced.
enum EnvelopeKind {
  /// A budget to spend down over the period.
  spending(
    'Spending',
    'Set a budget and spend against it',
  ),

  /// A pot to save into until the money is needed.
  savings(
    'Savings goal',
    'Put money aside towards a target and keep it there',
  );

  const EnvelopeKind(this.displayName, this.description);

  /// Human-readable name for display.
  final String displayName;

  /// Description explaining the behaviour.
  final String description;

  /// Whether this kind is measured against the spending alert thresholds.
  ///
  /// Only [spending] is. See the note on the enum: for [savings], 100% is
  /// success rather than an overspend, so the "nearing its budget" and
  /// "overspent" alerts are meaningless at best and alarming at worst.
  bool get usesSpendingAlerts => this == EnvelopeKind.spending;

  /// Whether this kind accumulates towards a goal.
  bool get isSavings => this == EnvelopeKind.savings;

  /// The kind stored under [name], falling back to [spending].
  ///
  /// The fallback matters: `envelopes.kind` is read straight out of SQLite, so
  /// a hand-edited row or a value written by a newer build must degrade to the
  /// original behaviour rather than throw on every envelope read.
  static EnvelopeKind fromName(String? name) {
    for (final kind in EnvelopeKind.values) {
      if (kind.name == name) return kind;
    }
    return EnvelopeKind.spending;
  }
}
