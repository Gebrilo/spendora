import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/data/repositories/transaction_repository_impl.dart';
import 'package:spendora/domain/enums/transaction_status.dart';

/// The SQL that decides which reported balance is the newest.
///
/// **What these tests prove:** that the query text still says what it is meant
/// to say. They pin it against an edit - `DESC` retyped as `ASC`, a dropped
/// `IS NOT NULL`, a lost `LIMIT 1` - each of which would change which balance
/// the account is reconciled to while leaving every other test green, because
/// `message_ingestion_service_test.dart` mocks this query rather than running
/// it.
///
/// **What they do not prove:** that the query behaves. Nothing here executes
/// any SQL. There is no database in this suite - `sqflite_sqlcipher` cannot
/// open an encrypted database in the Flutter test runner, which is why
/// `migrations.dart` keeps its statements in a pure function - so a clause
/// could be well-spelled and still wrong, and these tests would pass. The
/// proper cover is an in-memory database target; this is the cheap guard
/// against the specific typo, not a substitute for it.
void main() {
  group('latestWithReportedBalanceSql', () {
    final sql = TransactionRepositoryImpl.latestWithReportedBalanceSql;

    test('reads the transactions table', () {
      expect(sql, contains('FROM transactions'));
    });

    test('takes only rows whose message stated a balance', () {
      // The column is nullable precisely so "stated no balance" is
      // representable, so this filter is what makes the query meaningful: a
      // credit-card charge reports a limit and must not be treated as evidence
      // about a balance.
      expect(sql, contains('reported_balance_minor IS NOT NULL'));
    });

    test('excludes transactions the user ignored', () {
      // The user has said that row is not theirs, so the balance it quoted is
      // not evidence about their account. The literal is interpolated from the
      // enum, so renaming the value cannot leave the SQL behind.
      expect(sql, contains("status != '${TransactionStatus.ignored.name}'"));
      expect(sql, contains("status != 'ignored'"));
    });

    test('orders newest first', () {
      // The load-bearing clause. ASC here would reconcile the account to its
      // OLDEST reported balance - a stale figure on Home, with nothing failing.
      expect(sql, contains('ORDER BY transaction_date DESC'));
      expect(sql, isNot(contains('transaction_date ASC')));
    });

    test('takes exactly one row', () {
      expect(sql, contains('LIMIT 1'));
    });

    test('binds the account rather than interpolating it', () {
      // account_id is real data. It stays a bound parameter; only the
      // compile-time enum name above is interpolated.
      expect(sql, contains('account_id = ?'));
    });
  });

  /// The query a balance is derived from. Same caveat as the group above:
  /// nothing here executes any SQL, so this guards the specific typo and not
  /// the behaviour.
  group('affectingAccountSql', () {
    const sql = TransactionRepositoryImpl.affectingAccountSql;

    test('reads the transactions table', () {
      expect(sql, contains('FROM transactions'));
    });

    test('takes rows on the account', () {
      expect(sql, contains('account_id = ?'));
    });

    test('and rows that name it as where the money went', () {
      // The load-bearing clause, and the whole reason this query exists rather
      // than `getByAccount`. A transfer or an ATM withdrawal is one row against
      // the account the money *left*; without this the receiving account can
      // never find it, and cash withdrawn from a bank reads as having vanished.
      expect(sql, contains('transfer_to_account_id = ?'));
      expect(sql, contains(' OR '));
    });

    test('binds both, rather than interpolating either', () {
      // Both placeholders take the same account id, written twice because
      // sqflite binds positionally on this path.
      expect(sql.split('?'), hasLength(3));
    });

    test('does not filter by status', () {
      // Deliberate: which rows count towards a balance is `AccountBalanceSync`'s
      // decision, made in one place alongside the sign rules it belongs with.
      // A `status !=` here would be a second, invisible copy of that policy.
      expect(sql, isNot(contains('status')));
    });

    test('takes every matching row, not one', () {
      // `latestWithReportedBalanceSql` above wants exactly one row. This one
      // sums over all of them, so a LIMIT would silently truncate the balance.
      expect(sql, isNot(contains('LIMIT')));
    });
  });
}
