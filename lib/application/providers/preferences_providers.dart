import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/repositories/user_preferences_repository_impl.dart';
import '../../domain/entities/user_preferences.dart';
import '../../domain/repositories/user_preferences_repository.dart';
import 'repository_providers.dart';

/// Provider for UserPreferencesRepository.
final userPreferencesRepositoryProvider =
    Provider<UserPreferencesRepository>((ref) {
  return UserPreferencesRepositoryImpl(
    databaseProvider: ref.watch(databaseProvider),
  );
});

/// The stored user preferences.
final userPreferencesProvider = FutureProvider<UserPreferences>((ref) async {
  return ref.watch(userPreferencesRepositoryProvider).get();
});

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
