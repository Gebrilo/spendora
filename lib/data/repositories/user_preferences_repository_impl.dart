import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';

import '../../domain/entities/user_preferences.dart';
import '../../domain/enums/currency.dart';
import '../../domain/repositories/user_preferences_repository.dart';
import '../datasources/database_provider.dart';

/// SQLite-backed implementation of [UserPreferencesRepository].
///
/// The schema stores preferences as a single row pinned to `id = 1`, which
/// `_onCreate` inserts, so reads always find a row on a healthy database.
class UserPreferencesRepositoryImpl implements UserPreferencesRepository {
  static const _table = 'user_preferences';

  /// How this repository reaches SQLite, held as a function rather than as a
  /// [DatabaseProvider] so that [UserPreferencesRepositoryImpl.withDatabase]
  /// can supply an already-open one.
  final Future<Database> Function() _openDatabase;

  final _controller = StreamController<UserPreferences>.broadcast();

  UserPreferencesRepositoryImpl({required DatabaseProvider databaseProvider})
      : _openDatabase = (() => databaseProvider.database);

  /// Binds the repository to an already-open [database].
  ///
  /// The production constructor takes a [DatabaseProvider], which opens
  /// through SQLCipher — and `sqflite_common_ffi` has no SQLCipher build, so
  /// no test can obtain one. Without this seam the column mapping below could
  /// only ever be exercised against a fake repository, which is how
  /// `scan_lookback_days` came to be missing from [_toRow] with 645 tests
  /// green: an unwritten column simply reads back as its constructor default.
  ///
  /// Deliberately the narrowest widening available. It adds no public type, no
  /// method, and no production call site; the only thing it grants a caller is
  /// the choice of database.
  ///
  /// `@visibleForTesting` reports a call from `lib/` as
  /// `invalid_use_of_visible_for_testing_member`. Measured, because the
  /// distinction matters: that is a **warning**, not an error, and
  /// `analysis_options.yaml` has no `errors:` section promoting it. It does
  /// still take `flutter analyze` to exit 1, so a check that gates on the exit
  /// code catches it — but nothing here makes the code fail to compile, and a
  /// reader skimming warnings can miss it.
  @visibleForTesting
  UserPreferencesRepositoryImpl.withDatabase(Database database)
      : _openDatabase = (() async => database);

  Future<Database> get _db => _openDatabase();

  @override
  Future<UserPreferences> get() async {
    final db = await _db;
    final rows = await db.query(_table, where: 'id = ?', whereArgs: [1], limit: 1);

    if (rows.isEmpty) {
      // Defensive: recreate the singleton row rather than failing a read.
      //
      // Note this makes `get` a *write* on the empty-table path, and `_notify`
      // calls `get` without awaiting it — so a write can still be in flight
      // after `update` has returned. Anything that empties this table has to
      // hold a transaction or it races this INSERT and collides on
      // `user_preferences.id`; see `resetUserPreferences` in
      // `data/datasources/migrations.dart`.
      final defaults = UserPreferences.defaults();
      await db.insert(_table, {'id': 1, ..._toRow(defaults)});
      return defaults;
    }

    return _fromRow(rows.first);
  }

  /// Persists [preferences] and returns exactly what was stored.
  ///
  /// `envelope_warn_percent` carries no CHECK constraint, so the write is
  /// normalised first. The normalised entity — not the argument — is returned,
  /// so the caller can never be handed a value that disagrees with the row.
  @override
  Future<UserPreferences> update(UserPreferences preferences) async {
    final db = await _db;
    final stored = preferences.normalized();
    final changed = await db.update(
      _table,
      _toRow(stored),
      where: 'id = ?',
      whereArgs: [1],
    );

    if (changed == 0) {
      await db.insert(_table, {'id': 1, ..._toRow(stored)});
    }

    _notify();
    return stored;
  }

  @override
  Future<void> completeOnboarding() async {
    final current = await get();
    await update(current.copyWith(onboardingCompleted: true));
  }

  /// Restores every column to [UserPreferences.defaults], including clearing
  /// `display_name`, so it matches `DatabaseProvider.deleteAllData`.
  @override
  Future<UserPreferences> reset() async {
    return update(UserPreferences.defaults());
  }

  @override
  Stream<UserPreferences> watch() {
    _notify();
    return _controller.stream;
  }

  void _notify() {
    get().then((preferences) {
      if (!_controller.isClosed) _controller.add(preferences);
    });
  }

  /// Serialisation only — every key is written verbatim. Range enforcement
  /// belongs to [UserPreferences.normalized], which [update] applies first.
  Map<String, Object?> _toRow(UserPreferences preferences) => {
        'preferred_currency': preferences.preferredCurrency.code,
        'locale': preferences.locale,
        'first_day_of_budget_month': preferences.firstDayOfBudgetMonth,
        'scan_lookback_days': preferences.scanLookbackDays,
        'sweep_target_envelope_id': preferences.sweepTargetEnvelopeId,
        'biometric_lock_enabled': preferences.biometricLockEnabled ? 1 : 0,
        'require_auth_on_open': preferences.requireAuthOnOpen ? 1 : 0,
        'hide_amounts_in_app_switcher':
            preferences.hideAmountsInAppSwitcher ? 1 : 0,
        'generic_notifications': preferences.genericNotifications ? 1 : 0,
        'onboarding_completed': preferences.onboardingCompleted ? 1 : 0,
        'theme_mode': preferences.themeMode.name,
        'display_name': preferences.displayName,
        'notify_envelope_threshold': preferences.notifyEnvelopeThreshold ? 1 : 0,
        'notify_salary': preferences.notifySalary ? 1 : 0,
        'notify_summary': preferences.notifySummary ? 1 : 0,
        'notify_needs_review': preferences.notifyNeedsReview ? 1 : 0,
        'envelope_warn_percent': preferences.envelopeWarnPercent,
        'updated_at': preferences.updatedAt.toIso8601String(),
      };

  /// Deserialisation only. The per-column fallbacks below duplicate
  /// [UserPreferences.defaults] — see that factory for the full list of places
  /// these values are restated.
  ///
  /// Deliberately does not clamp `envelope_warn_percent`: an out-of-range row
  /// is surfaced as-is so it stays diagnosable, and the fallback covers only a
  /// NULL column, not a stored `0` or `100`. The next write normalises it.
  ///
  /// `scan_lookback_days` is read the same way and for the same reason. It has
  /// no CHECK either, and `SmsScanConfig.fromPreferences` clamps at the point
  /// of use — the only place a bad value could do harm.
  UserPreferences _fromRow(Map<String, Object?> row) {
    final updatedAt = row['updated_at'] as String?;

    return UserPreferences(
      preferredCurrency:
          Currency.fromCode(row['preferred_currency'] as String? ?? 'EGP') ??
              Currency.egp,
      locale: row['locale'] as String? ?? 'en_EG',
      firstDayOfBudgetMonth:
          (row['first_day_of_budget_month'] as num?)?.toInt() ?? 1,
      scanLookbackDays: (row['scan_lookback_days'] as num?)?.toInt() ?? 90,
      sweepTargetEnvelopeId: row['sweep_target_envelope_id'] as String?,
      biometricLockEnabled: _asBool(row['biometric_lock_enabled']),
      requireAuthOnOpen: _asBool(row['require_auth_on_open'], fallback: true),
      hideAmountsInAppSwitcher:
          _asBool(row['hide_amounts_in_app_switcher'], fallback: true),
      genericNotifications: _asBool(row['generic_notifications']),
      onboardingCompleted: _asBool(row['onboarding_completed']),
      themeMode: ThemeMode.values.firstWhere(
        (mode) => mode.name == row['theme_mode'],
        orElse: () => ThemeMode.system,
      ),
      displayName: row['display_name'] as String?,
      notifyEnvelopeThreshold:
          _asBool(row['notify_envelope_threshold'], fallback: true),
      notifySalary: _asBool(row['notify_salary'], fallback: true),
      notifySummary: _asBool(row['notify_summary'], fallback: true),
      notifyNeedsReview: _asBool(row['notify_needs_review'], fallback: true),
      envelopeWarnPercent: (row['envelope_warn_percent'] as num?)?.toInt() ?? 80,
      updatedAt: updatedAt == null ? DateTime.now() : DateTime.parse(updatedAt),
    );
  }

  bool _asBool(Object? value, {bool fallback = false}) {
    if (value is num) return value == 1;
    return fallback;
  }
}
