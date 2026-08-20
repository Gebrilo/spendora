/// Schema migrations, expressed as plain SQL so they can be unit-tested.
///
/// `sqflite_common_ffi` has no SQLCipher build, so an encrypted database cannot
/// be opened in the Flutter test runner. Keeping the statements in a pure
/// function lets the migration be verified without one.
library;

/// Columns introduced in version 2.
///
/// Any change here must be mirrored in `DatabaseProvider._onCreate`, which
/// builds a version 2 schema directly for fresh installs. A fresh create and an
/// upgraded version 1 database must end up with identical schemas.
const _v2 = <String>[
  'ALTER TABLE user_preferences ADD COLUMN display_name TEXT',
  'ALTER TABLE user_preferences ADD COLUMN notify_envelope_threshold INTEGER NOT NULL DEFAULT 1',
  'ALTER TABLE user_preferences ADD COLUMN notify_salary INTEGER NOT NULL DEFAULT 1',
  'ALTER TABLE user_preferences ADD COLUMN notify_summary INTEGER NOT NULL DEFAULT 1',
  'ALTER TABLE user_preferences ADD COLUMN notify_needs_review INTEGER NOT NULL DEFAULT 1',
  'ALTER TABLE user_preferences ADD COLUMN envelope_warn_percent INTEGER NOT NULL DEFAULT 80',
  'ALTER TABLE envelopes ADD COLUMN last_alert_level INTEGER NOT NULL DEFAULT 0',
];

/// Columns introduced in version 3: the savings/goal envelope kind.
///
/// Any change here must be mirrored in `DatabaseProvider._onCreate`, as with
/// [_v2] above.
///
/// `kind` defaults to `'spending'`, which is what makes the upgrade safe:
/// every envelope that already exists was created as a budget to spend down,
/// and must keep behaving that way. A default of `'savings'`, or a nullable
/// column read as savings, would silently reinterpret the whole of an existing
/// budget - and would stop budget alerts firing for any of it.
///
/// `target_amount_minor` is nullable on purpose: NULL means "no goal set",
/// which is the correct state for every pre-v3 row and for a spending
/// envelope. A `NOT NULL DEFAULT 0` would be indistinguishable from a goal of
/// zero.
const _v3 = <String>[
  "ALTER TABLE envelopes ADD COLUMN kind TEXT NOT NULL DEFAULT 'spending'",
  'ALTER TABLE envelopes ADD COLUMN target_amount_minor INTEGER',
];

/// The statements needed to move a database from [from] to [to].
///
/// Returns them in the order they must run. An empty list means no work.
List<String> migrationStatements({required int from, required int to}) {
  final statements = <String>[];
  if (from < 2 && to >= 2) statements.addAll(_v2);
  if (from < 3 && to >= 3) statements.addAll(_v3);
  return statements;
}
