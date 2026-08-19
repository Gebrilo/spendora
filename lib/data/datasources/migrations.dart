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

/// The statements needed to move a database from [from] to [to].
///
/// Returns them in the order they must run. An empty list means no work.
List<String> migrationStatements({required int from, required int to}) {
  final statements = <String>[];
  if (from < 2 && to >= 2) statements.addAll(_v2);
  return statements;
}
