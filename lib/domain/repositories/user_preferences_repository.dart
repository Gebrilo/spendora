import '../entities/user_preferences.dart';

/// Repository interface for UserPreferences persistence.
abstract class UserPreferencesRepository {
  /// Retrieves the current user preferences.
  Future<UserPreferences> get();

  /// Updates user preferences.
  Future<UserPreferences> update(UserPreferences preferences);

  /// Marks onboarding as completed.
  Future<void> completeOnboarding();

  /// Resets all preferences to defaults.
  Future<UserPreferences> reset();

  /// Watch user preferences for changes.
  Stream<UserPreferences> watch();
}
