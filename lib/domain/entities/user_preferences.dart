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

  /// What to call the user in greetings. Null until onboarding collects it.
  final String? displayName;

  /// Whether to warn when an envelope nears or exceeds its budget.
  final bool notifyEnvelopeThreshold;

  /// Whether to announce detected salary deposits.
  final bool notifySalary;

  /// Whether to send weekly and month-start summaries.
  final bool notifySummary;

  /// Whether to announce imported transactions awaiting review.
  final bool notifyNeedsReview;

  /// Percentage of an envelope's budget that triggers the first warning.
  final int envelopeWarnPercent;

  /// When preferences were last modified
  final DateTime updatedAt;

  /// Lowest accepted [envelopeWarnPercent]. Warning any earlier fires while
  /// half the envelope is still unspent, which trains the user to ignore it.
  static const int minEnvelopeWarnPercent = 50;

  /// Highest accepted [envelopeWarnPercent]. Warning any later leaves no room
  /// to change course, and 100 would collide with the "exceeded" alert.
  static const int maxEnvelopeWarnPercent = 95;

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
    this.displayName,
    this.notifyEnvelopeThreshold = true,
    this.notifySalary = true,
    this.notifySummary = true,
    this.notifyNeedsReview = true,
    this.envelopeWarnPercent = 80,
    required this.updatedAt,
  });

  /// Creates default preferences.
  ///
  /// These values are mirrored by SQL `DEFAULT` clauses in three other places
  /// that must stay in agreement: `DatabaseProvider._onCreate`, the
  /// `ALTER TABLE` statements in `data/datasources/migrations.dart`, and the
  /// `UPDATE user_preferences` inside `DatabaseProvider.deleteAllData`.
  factory UserPreferences.defaults() {
    return UserPreferences(
      updatedAt: DateTime.now(),
    );
  }

  /// Creates a copy with updated fields.
  ///
  /// Passing `displayName: null` leaves the current name in place, since null
  /// is indistinguishable from "not supplied". Pass `clearDisplayName: true`
  /// to actually erase it.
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
    String? displayName,
    bool clearDisplayName = false,
    bool? notifyEnvelopeThreshold,
    bool? notifySalary,
    bool? notifySummary,
    bool? notifyNeedsReview,
    int? envelopeWarnPercent,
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
      displayName:
          clearDisplayName ? null : (displayName ?? this.displayName),
      notifyEnvelopeThreshold:
          notifyEnvelopeThreshold ?? this.notifyEnvelopeThreshold,
      notifySalary: notifySalary ?? this.notifySalary,
      notifySummary: notifySummary ?? this.notifySummary,
      notifyNeedsReview: notifyNeedsReview ?? this.notifyNeedsReview,
      envelopeWarnPercent: envelopeWarnPercent ?? this.envelopeWarnPercent,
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
        displayName,
        notifyEnvelopeThreshold,
        notifySalary,
        notifySummary,
        notifyNeedsReview,
        envelopeWarnPercent,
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
