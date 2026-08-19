import 'package:equatable/equatable.dart';
import '../enums/currency.dart';

/// User preferences for the application.
///
/// Stored locally and never transmitted.
class UserPreferences extends Equatable {
  /// Preferred currency for new accounts/envelopes
  final Currency preferredCurrency;

  /// Locale for formatting (e.g., "en_EG", "ar_EG")
  final String locale;

  /// First day of the budget month (1-28)
  final int firstDayOfBudgetMonth;

  /// Whether biometric lock is enabled
  final bool biometricLockEnabled;

  /// Whether to require authentication on app open
  final bool requireAuthOnOpen;

  /// Privacy: hide amounts in app switcher
  final bool hideAmountsInAppSwitcher;

  /// Privacy: show generic notification content
  final bool genericNotifications;

  /// Whether onboarding has been completed
  final bool onboardingCompleted;

  /// Dark mode preference
  final ThemeMode themeMode;

  /// When preferences were last modified
  final DateTime updatedAt;

  const UserPreferences({
    this.preferredCurrency = Currency.egp,
    this.locale = 'en_EG',
    this.firstDayOfBudgetMonth = 1,
    this.biometricLockEnabled = false,
    this.requireAuthOnOpen = true,
    this.hideAmountsInAppSwitcher = true,
    this.genericNotifications = false,
    this.onboardingCompleted = false,
    this.themeMode = ThemeMode.system,
    required this.updatedAt,
  });

  /// Creates default preferences.
  factory UserPreferences.defaults() {
    return UserPreferences(
      updatedAt: DateTime.now(),
    );
  }

  /// Creates a copy with updated fields.
  UserPreferences copyWith({
    Currency? preferredCurrency,
    String? locale,
    int? firstDayOfBudgetMonth,
    bool? biometricLockEnabled,
    bool? requireAuthOnOpen,
    bool? hideAmountsInAppSwitcher,
    bool? genericNotifications,
    bool? onboardingCompleted,
    ThemeMode? themeMode,
  }) {
    return UserPreferences(
      preferredCurrency: preferredCurrency ?? this.preferredCurrency,
      locale: locale ?? this.locale,
      firstDayOfBudgetMonth: firstDayOfBudgetMonth ?? this.firstDayOfBudgetMonth,
      biometricLockEnabled: biometricLockEnabled ?? this.biometricLockEnabled,
      requireAuthOnOpen: requireAuthOnOpen ?? this.requireAuthOnOpen,
      hideAmountsInAppSwitcher: hideAmountsInAppSwitcher ?? this.hideAmountsInAppSwitcher,
      genericNotifications: genericNotifications ?? this.genericNotifications,
      onboardingCompleted: onboardingCompleted ?? this.onboardingCompleted,
      themeMode: themeMode ?? this.themeMode,
      updatedAt: DateTime.now(),
    );
  }

  @override
  List<Object?> get props => [
        preferredCurrency,
        locale,
        firstDayOfBudgetMonth,
        biometricLockEnabled,
        requireAuthOnOpen,
        hideAmountsInAppSwitcher,
        genericNotifications,
        onboardingCompleted,
        themeMode,
        updatedAt,
      ];
}

/// Theme mode preference.
enum ThemeMode {
  /// Follow system setting
  system,

  /// Always light
  light,

  /// Always dark
  dark,
}
