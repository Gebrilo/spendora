import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/user_preferences_repository_impl.dart';
import '../../domain/entities/user_preferences.dart';
import '../../domain/repositories/user_preferences_repository.dart';
import 'budget_providers.dart';
import 'repository_providers.dart';

/// Provider for UserPreferencesRepository.
final userPreferencesRepositoryProvider =
    Provider<UserPreferencesRepository>((ref) {
  return UserPreferencesRepositoryImpl(
    databaseProvider: ref.watch(databaseProvider),
  );
});

/// The stored user preferences.
///
/// Republished by hand: every setter in [PreferencesActions] invalidates this
/// after its write. That covers everything the UI drives and nothing else —
/// see the note on `BudgetCycleService._repointSweepTarget`, which writes
/// through the repository directly and leaves this provider stale for the rest
/// of the session. [UserPreferencesRepository.watch] exists and would close
/// that, but wiring it here is not the small change it appears to be; the
/// attempt is written up in the plan doc under "The stale sweep tile".
final userPreferencesProvider = FutureProvider<UserPreferences>((ref) async {
  return ref.watch(userPreferencesRepositoryProvider).get();
});

/// Serves preferences that `main()` already loaded before `runApp`.
///
/// Startup loads preferences ahead of the first frame so the router can gate
/// first-run users synchronously; without this override the same row would be
/// read from the database a second time and the first frame would render
/// without it.
///
/// The preloaded value is handed out **once**. Every setter in
/// [PreferencesActions] invalidates [userPreferencesProvider] to publish a
/// write, so a plain `overrideWith((ref) => preferences)` would replay the
/// stale startup snapshot forever and every toggle would appear to revert.
Override preloadedUserPreferencesOverride(UserPreferences preferences) {
  UserPreferences? pending = preferences;

  return userPreferencesProvider.overrideWith((ref) {
    final preloaded = pending;
    if (preloaded != null) {
      pending = null;
      // Returned synchronously, so the provider is AsyncData on the first read.
      return preloaded;
    }
    return ref.watch(userPreferencesRepositoryProvider).get();
  });
}

/// Write operations on user preferences.
///
/// Toggles previously only changed local widget state, so they reverted on
/// every restart. Each setter persists and then refreshes
/// [userPreferencesProvider].
class PreferencesActions {
  final Ref _ref;

  PreferencesActions(this._ref);

  Future<void> setBiometricLock({required bool enabled}) =>
      _apply((current) => current.copyWith(biometricLockEnabled: enabled));

  Future<void> setRequireAuthOnOpen({required bool enabled}) =>
      _apply((current) => current.copyWith(requireAuthOnOpen: enabled));

  Future<void> setHideAmounts({required bool enabled}) =>
      _apply((current) => current.copyWith(hideAmountsInAppSwitcher: enabled));

  Future<void> setGenericNotifications({required bool enabled}) =>
      _apply((current) => current.copyWith(genericNotifications: enabled));

  Future<void> setThemeMode(ThemeMode mode) =>
      _apply((current) => current.copyWith(themeMode: mode));

  /// Sets the day of the month the budget cycle starts on.
  ///
  /// Invalidates the current-period provider as well as preferences, because
  /// moving the cycle day re-cuts the period the budget is measured over -
  /// BudgetCycleService acts on the change the next time the period is read, and
  /// the budget screens would otherwise keep showing the old boundaries until
  /// something else happened to refresh them.
  ///
  /// Clamped to 1-28. A cycle day of 29, 30 or 31 does not exist in every month,
  /// and while the period arithmetic clamps such a day per month, offering it
  /// would promise a boundary the calendar cannot keep.
  Future<void> setFirstDayOfBudgetMonth(int day) async {
    await _apply(
      (current) => current.copyWith(firstDayOfBudgetMonth: day.clamp(1, 28)),
    );
    _ref.invalidate(currentBudgetPeriodProvider);
  }

  /// Nominates the savings envelope that receives leftover money at the end of a
  /// cycle, or clears it with null so nothing is swept.
  Future<void> setSweepTargetEnvelope(String? envelopeId) async {
    await _apply(
      (current) => current.copyWith(
        sweepTargetEnvelopeId: envelopeId,
        clearSweepTarget: envelopeId == null,
      ),
    );
    _ref.invalidate(currentBudgetPeriodProvider);
  }

  /// Stores the greeting name. Blank or whitespace-only input clears it.
  Future<void> setDisplayName(String? name) {
    final trimmed = name?.trim() ?? '';
    return _apply(
      (current) => current.copyWith(
        displayName: trimmed.isEmpty ? null : trimmed,
        clearDisplayName: trimmed.isEmpty,
      ),
    );
  }

  /// Marks the first-run flow as finished so the router stops gating the app.
  ///
  /// Not routed through [_apply]: completion is a one-way latch the repository
  /// writes directly, rather than a field copied off the current snapshot.
  Future<void> completeOnboarding() async {
    await _ref.read(userPreferencesRepositoryProvider).completeOnboarding();
    _ref.invalidate(userPreferencesProvider);
  }

  Future<void> setNotifyEnvelopeThreshold({required bool enabled}) =>
      _apply((current) => current.copyWith(notifyEnvelopeThreshold: enabled));

  Future<void> setNotifySalary({required bool enabled}) =>
      _apply((current) => current.copyWith(notifySalary: enabled));

  Future<void> setNotifySummary({required bool enabled}) =>
      _apply((current) => current.copyWith(notifySummary: enabled));

  Future<void> setNotifyNeedsReview({required bool enabled}) =>
      _apply((current) => current.copyWith(notifyNeedsReview: enabled));

  /// Sets the envelope warning threshold, clamped to the supported range.
  ///
  /// Clamping here rather than rejecting keeps a stray slider or deep-linked
  /// value usable; the repository normalises again as a backstop, so this is
  /// about what the UI reads back, not about correctness of the stored row.
  Future<void> setEnvelopeWarnPercent(int percent) => _apply(
        (current) => current.copyWith(
          envelopeWarnPercent: percent.clamp(
            UserPreferences.minEnvelopeWarnPercent,
            UserPreferences.maxEnvelopeWarnPercent,
          ),
        ),
      );

  /// Sets how far back a scan reads, clamped to the supported range.
  ///
  /// Clamped here as well as in `SmsScanConfig.fromPreferences`, and the two
  /// are not redundant: they defend different things. This one bounds what the
  /// app will ever *store*, so every caller of this setter - the import
  /// screen's picker today, anything else later - gets the same bounds without
  /// having to know them. That one bounds what the app will ever *act on*, and
  /// exists for a value that never came through a setter at all: a row written
  /// by an older build, restored from a backup, or edited by hand.
  ///
  /// [UserPreferences] itself stays unclamped on purpose, so such a value
  /// survives a read intact and stays diagnosable rather than being quietly
  /// normalised on its way through.
  Future<void> setScanLookbackDays(int days) => _apply(
        (current) => current.copyWith(
          scanLookbackDays: days.clamp(
            UserPreferences.minScanLookbackDays,
            UserPreferences.maxScanLookbackDays,
          ),
        ),
      );

  Future<void> _apply(
    UserPreferences Function(UserPreferences current) change,
  ) async {
    final repository = _ref.read(userPreferencesRepositoryProvider);
    final current = await repository.get();
    await repository.update(change(current));
    _ref.invalidate(userPreferencesProvider);
  }
}

/// Provider for preference write operations.
final preferencesActionsProvider =
    Provider<PreferencesActions>(PreferencesActions.new);
