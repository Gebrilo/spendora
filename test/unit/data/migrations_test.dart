import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/data/datasources/database_provider.dart';
import 'package:spendora/data/datasources/migrations.dart';

void main() {
  group('migrationStatements', () {
    test('upgrading from v1 adds every v2 column', () {
      final statements = migrationStatements(from: 1, to: 2);

      expect(statements, hasLength(7));
      expect(statements.where((s) => s.contains('user_preferences')), hasLength(6));
      expect(statements.where((s) => s.contains('envelopes')), hasLength(1));
      for (final statement in statements) {
        expect(statement, startsWith('ALTER TABLE '));
        expect(statement, contains('ADD COLUMN'));
      }
    });

    test('display_name is nullable so existing rows survive', () {
      final statements = migrationStatements(from: 1, to: 2);
      final displayName = statements.firstWhere((s) => s.contains('display_name'));
      expect(displayName, isNot(contains('NOT NULL')));
    });

    test('notification columns default to enabled', () {
      final statements = migrationStatements(from: 1, to: 2);
      final notify = statements.where((s) => s.contains('notify_'));
      expect(notify, hasLength(4));
      for (final statement in notify) {
        expect(statement, contains('NOT NULL DEFAULT 1'));
      }
    });

    test('warn percent defaults to 80 and alert level to 0', () {
      final statements = migrationStatements(from: 1, to: 2);
      expect(statements.firstWhere((s) => s.contains('envelope_warn_percent')), contains('DEFAULT 80'));
      expect(statements.firstWhere((s) => s.contains('last_alert_level')), contains('DEFAULT 0'));
    });

    test('upgrading from v2 adds the savings envelope columns', () {
      final statements = migrationStatements(from: 2, to: 3);

      expect(statements, hasLength(2));
      for (final statement in statements) {
        expect(statement, startsWith('ALTER TABLE envelopes ADD COLUMN '));
      }
      expect(statements.any((s) => s.contains(' kind ')), isTrue);
      expect(statements.any((s) => s.contains(' target_amount_minor ')), isTrue);
    });

    test('existing envelopes migrate to the spending kind', () {
      // The whole safety of this migration. Every envelope that already
      // exists was created as a budget to spend down, and reinterpreting any
      // of them as a savings goal would both change what its figures mean and
      // switch its budget alerts off.
      final kind = migrationStatements(from: 2, to: 3)
          .firstWhere((s) => s.contains('kind'));

      expect(kind, contains("NOT NULL DEFAULT 'spending'"));
    });

    test('the goal column is nullable so "no goal" stays distinguishable', () {
      final target = migrationStatements(from: 2, to: 3)
          .firstWhere((s) => s.contains('target_amount_minor'));

      // NOT NULL DEFAULT 0 would read back as a goal of zero on every
      // pre-v3 row, which is not the same thing as no goal at all.
      expect(target.contains('NOT NULL'), isFalse);
      expect(target.contains('DEFAULT'), isFalse);
    });

    test('a v1 database is taken all the way to v3 in one pass', () {
      final statements = migrationStatements(from: 1, to: 3);

      expect(statements, hasLength(9));
      // v2 before v3: the order the statements are returned in is the order
      // they are executed in.
      expect(
        statements.indexWhere((s) => s.contains('last_alert_level')),
        lessThan(statements.indexWhere((s) => s.contains('kind'))),
      );
    });

    test('stopping at v2 does not apply the v3 columns', () {
      final statements = migrationStatements(from: 1, to: 2);

      expect(statements.any((s) => s.contains('kind')), isFalse);
      expect(
        statements.any((s) => s.contains('target_amount_minor')),
        isFalse,
      );
    });

    test('already-current database needs no work', () {
      expect(migrationStatements(from: 2, to: 2), isEmpty);
      expect(migrationStatements(from: 3, to: 3), isEmpty);
      expect(migrationStatements(from: 4, to: 4), isEmpty);
    });

    test('upgrading from v3 adds the reported-balance column', () {
      final statements = migrationStatements(from: 3, to: 4);

      expect(statements, hasLength(1));
      expect(statements.single, startsWith('ALTER TABLE transactions '));
      expect(statements.single, contains('ADD COLUMN'));
    });

    // The column definition is shared with DatabaseProvider._onCreate rather
    // than retyped there, so this assertion covers both. _v2 and _v3 rely on a
    // comment asking the next person to mirror them by hand and nothing checks
    // that they did - a fresh install could diverge from an upgraded one in
    // silence. This one cannot.
    test('the reported-balance column is the one _onCreate uses', () {
      final statements = migrationStatements(from: 3, to: 4);

      expect(statements.single, contains(reportedBalanceColumn));
    });

    test('the reported-balance column is nullable so "no balance stated" '
        'stays distinguishable', () {
      final statement = migrationStatements(from: 3, to: 4).single;

      // NOT NULL DEFAULT 0 would read back as a balance of zero on every
      // pre-v4 row and on every credit-card charge, which is not the same
      // thing as the message having stated no balance at all.
      expect(statement.contains('NOT NULL'), isFalse);
      expect(statement.contains('DEFAULT'), isFalse);
    });

    test('stopping at v3 does not apply the v4 column', () {
      final statements = migrationStatements(from: 1, to: 3);

      expect(
        statements.any((s) => s.contains('reported_balance_minor')),
        isFalse,
      );
    });

    test('a v1 database is taken all the way to v4 in one pass', () {
      final statements = migrationStatements(from: 1, to: 4);

      expect(statements, hasLength(10));
      // v3 before v4: the order the statements are returned in is the order
      // they are executed in.
      expect(
        statements.indexWhere((s) => s.contains('kind')),
        lessThan(
          statements.indexWhere((s) => s.contains('reported_balance_minor')),
        ),
      );
    });

    test('upgrading from v5 adds the opening-balance column and fills it', () {
      final statements = migrationStatements(from: 5, to: 6);

      expect(statements, hasLength(2));
      expect(statements.first, startsWith('ALTER TABLE accounts ADD COLUMN '));
      expect(statements.last, startsWith('UPDATE accounts SET '));
    });

    test('the opening-balance column is the one _onCreate uses', () {
      // Shared with `DatabaseProvider._onCreate` as a constant rather than
      // retyped there, so this assertion covers both and a fresh install cannot
      // diverge from an upgraded one in silence.
      final statements = migrationStatements(from: 5, to: 6);

      expect(statements.first, contains(openingBalanceColumn));
    });

    test('the opening balance is NOT NULL with a zero default', () {
      // Unlike the nullable columns above there is no "unset" state to
      // represent: an account opened holding nothing holds zero, and a NULL
      // would have to be read as zero at every use anyway.
      final statement = migrationStatements(from: 5, to: 6).first;

      expect(statement, contains('NOT NULL'));
      expect(statement, contains('DEFAULT 0'));
    });

    test('existing accounts inherit their current balance as the opening one',
        () {
      // The substance of the migration, and the reason it is two statements
      // rather than one. Left at DEFAULT 0, every account on an install whose
      // bank quotes no balance - a cash-only user, or a credit card, which
      // quotes an available limit - would derive a balance of zero.
      final update = migrationStatements(from: 5, to: 6).last;

      expect(
        update,
        'UPDATE accounts SET opening_balance_minor = current_balance_minor',
      );
    });

    test('the backfill runs after the column it fills is added', () {
      // Returned in the order they are executed in, and reversing these two
      // would fail on a column that does not exist yet.
      final statements = migrationStatements(from: 5, to: 6);

      expect(
        statements.indexWhere((s) => s.startsWith('ALTER TABLE')),
        lessThan(statements.indexWhere((s) => s.startsWith('UPDATE'))),
      );
    });

    test('stopping at v5 does not apply the v6 column', () {
      final statements = migrationStatements(from: 1, to: 5);

      expect(
        statements.any((s) => s.contains('opening_balance_minor')),
        isFalse,
      );
    });
  });

  group('v7 — the scan lookback window', () {
    test('upgrading from v6 adds the scan-lookback column', () {
      final statements = migrationStatements(from: 6, to: 7);

      expect(statements, hasLength(1));
      expect(statements.single, contains('ALTER TABLE user_preferences'));
      expect(statements.single, contains('scan_lookback_days'));
    });

    test('the scan-lookback column is the one _onCreate uses', () {
      // Two halves, and the first alone does not prove the claim. That the
      // migration ends with the constant says nothing about what `_onCreate`
      // does; retyping the definition there as a literal - even a drifted one
      // reading DEFAULT 7 - leaves this whole suite green while a fresh
      // install scans a week and an upgraded one scans 90 days.
      //
      // So the second half reads the DDL and requires the *interpolation*
      // rather than any particular text. That is the only form in which the
      // two cannot describe the column differently, and it is checkable from
      // Dart because `_onCreate` is a SQL string rather than code.
      expect(migrationStatements(from: 6, to: 7).single,
          endsWith(scanLookbackColumn));

      final ddl =
          File('lib/data/datasources/database_provider.dart').readAsStringSync();

      expect(
        ddl,
        contains(r'$scanLookbackColumn'),
        reason: 'The user_preferences CREATE TABLE must interpolate '
            'scanLookbackColumn, not retype its definition.',
      );
    });

    test('the window is NOT NULL and defaults to the 90 days the app already '
        'scanned', () {
      // There is no "unset" state to represent: every install scans some
      // window. A NULL would have to be read as 90 at every use anyway.
      expect(scanLookbackColumn, contains('NOT NULL'));
      expect(scanLookbackColumn, contains('DEFAULT 90'));
    });

    test('stopping at v6 does not apply the v7 column', () {
      expect(
        migrationStatements(from: 5, to: 6).join(' '),
        isNot(contains('scan_lookback_days')),
      );
    });

    test('a v1 database is taken all the way to v7 in one pass', () {
      final statements = migrationStatements(from: 1, to: 7);

      expect(statements.first, contains('display_name'));
      expect(statements.last, contains('scan_lookback_days'));
    });
  });

  group('the declared schema version', () {
    // Not part of the v7 group: this is a permanent invariant about
    // migrations.dart rather than anything to do with the scan window, and
    // filed under v7 it would still be the thing reporting a missed bump at
    // v8.
    test('DatabaseProvider declares the newest version the migrations know',
        () {
      // Nothing else catches a forgotten bump. The ALTER simply never runs,
      // every reader falls back to its default, and the app looks correct
      // while the new column silently does not exist.
      expect(
        migrationStatements(
            from: DatabaseProvider.databaseVersion - 1,
            to: DatabaseProvider.databaseVersion),
        isNotEmpty,
        reason: 'v${DatabaseProvider.databaseVersion} has no migration, so the '
            'declared version has run ahead of migrations.dart.',
      );
      expect(
        migrationStatements(
            from: DatabaseProvider.databaseVersion,
            to: DatabaseProvider.databaseVersion + 1),
        isEmpty,
        reason: 'migrations.dart knows a version newer than the declared '
            '${DatabaseProvider.databaseVersion}, so onUpgrade will never run '
            'it.',
      );
    });
  });
}
