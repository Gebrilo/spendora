import 'account_type.dart';

/// Whether an account holds the user's money or records money they owe.
///
/// The distinction the app was missing: a credit card ran through the same
/// arithmetic as a current account, so spending on it read as a hole in the
/// user's cash instead of as debt.
///
/// Pairs with [AccountType], which stays presentational by default: the type
/// decides what an account is called and which icon it wears, and seeds the
/// class via [defaultFor], but which way a balance signs is this enum's
/// question.
///
/// ## Sign convention
///
/// `Account.currentBalance` is always signed from the holder's point of view.
/// An asset account holds positive money. A liability account holds negative
/// money — owing E£1,000 stores −1000. Outstanding debt and available credit
/// are projections of that one figure and are never stored; see
/// `Account.outstandingBalance`.
enum AccountClass {
  /// Money the user has. Balance is normally positive.
  asset('asset'),

  /// Money the user owes. Balance is normally negative.
  liability('liability');

  const AccountClass(this.wireName);

  /// Stored in `accounts.account_class`. Kept separate from [name] so renaming
  /// the Dart constant cannot silently orphan every existing row.
  ///
  /// These two strings are a permanent contract, not an implementation detail:
  /// the v8 migration writes `'liability'` as a raw SQL literal, and nothing
  /// links that literal to this field at compile time in either direction.
  /// `account_class_test.dart` pins them for that reason.
  ///
  /// Do not close that gap by interpolating `AccountClass.liability.wireName`
  /// into the migration. Migration text is frozen history — it has to keep
  /// describing what it did on the day it ran — and interpolating live code
  /// means a later rename silently rewrites it, leaving two installs that
  /// upgraded at different times disagreeing about what their rows say. The
  /// raw literal paired with the pinning test is the right arrangement: the
  /// literal stays frozen, and the test fails loudly if this field drifts.
  final String wireName;

  /// The class stored under [wireName], or [asset] if it names none.
  ///
  /// Falls back rather than throwing because `accounts.account_class` is read
  /// straight out of SQLite, where a value this build does not know can still
  /// turn up: a hand-edited row, a corrupted one, a restored backup, or a
  /// value written by a newer build sharing the same schema version. None of
  /// those should throw on every account read.
  ///
  /// (Not, note, the reverse-migration case. A database written by a newer
  /// schema version and opened by an older one never reaches this method:
  /// `DatabaseProvider` registers no `onDowngrade`, so sqflite throws while
  /// opening, before a row is read.)
  ///
  /// ## The fallback is not a safe default
  ///
  /// `EnvelopeKind.fromName` falls back to `spending`, and guessing wrong
  /// there only over-alerts — visibly, in front of the user. This fallback is
  /// the opposite. An unreadable `'liability'` silently reclassifies a card as
  /// an asset and folds its negative balance back into the cash pool, which is
  /// the exact bug this enum was added to fix, reintroduced with no error and
  /// no symptom to notice.
  ///
  /// So at a persistence boundary, compose the two rather than choosing
  /// between them: fall back to [defaultFor] instead of accepting the [asset]
  /// this method hands back, but let a stored value that parses win. The class
  /// is settable independently of the type, so a user who moved an account out
  /// of its default meant it. Reaching straight for `defaultFor(type)` and
  /// ignoring the column is the mirror-image bug — and it passes the obvious
  /// credit-card test while quietly overwriting every deliberate choice.
  ///
  /// Today that composition guards only a null column: a value that is present
  /// but unreadable is indistinguishable here from a valid `'asset'`. Closing
  /// that needs a parse able to answer "no", so expect the boundary to move to
  /// a nullable form of this method — `tryFromWireName(stored) ??
  /// defaultFor(type)` — with this total version retired at the same time.
  /// `AccountModel.toEntity` is where it will be needed; the `type` there is
  /// resolved inline inside the `Account(...)` call and will have to be
  /// hoisted into a local first.
  static AccountClass fromWireName(String? wireName) {
    for (final value in values) {
      if (value.wireName == wireName) return value;
    }
    return asset;
  }

  /// The class an account of [type] gets when nothing else says otherwise.
  ///
  /// Used both by `Account.create` and by the v8 backfill, so a card created
  /// before the migration and one created after it land in the same class.
  static AccountClass defaultFor(AccountType type) {
    return type == AccountType.creditCard ? liability : asset;
  }

  /// Whether balances on this account are debt rather than money held.
  bool get isLiability => this == AccountClass.liability;
}
