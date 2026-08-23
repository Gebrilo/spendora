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

  /// How many days of SMS history a scan reads.
  ///
  /// Was a hardcoded 90 in three places: `SmsScanConfig.lookbackPeriod`
  /// (`message_source.dart`), `SmsInboxReader.readBankMessages`, and the prose
  /// on the import screen. 90 remains the default, so an existing install
  /// reads the same window it always has. The message cap derived from it
  /// does change — see `SmsScanConfig.fromPreferences`.
  ///
  /// A fourth set of mentions was prose only: `scan_task.dart` described the
  /// sweep as re-reading "the same 90-day window" in the comments on
  /// `scanFrequency`, on the first-sweep delay, and on the alert-suppression
  /// rule. None of those read this field, so nothing failed when the default
  /// stopped being what a scan uses; they were corrected by hand when the
  /// setting was wired up, and any future one has to be too.
  ///
  /// Not clamped here. A row written by an older build, or edited by hand, is
  /// read back verbatim so the bad value stays diagnosable — the same rule
  /// [envelopeWarnPercent] follows. `SmsScanConfig.fromPreferences` clamps at
  /// the point of use, which is also the only place a bad value could do harm.
  final int scanLookbackDays;

  /// The savings envelope that receives whatever is left in the spending
  /// envelopes when a budget cycle ends.
  ///
  /// Null means no target has been chosen, and a rollover then leaves the
  /// leftovers where they are rather than guessing an envelope to move real
  /// money into. Held as a plain id rather than an EnvelopeId so that a
  /// preferences row survives the envelope being deleted: the rollover resolves
  /// it and skips the sweep if it no longer exists.
  final String? sweepTargetEnvelopeId;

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

  /// Lowest accepted [scanLookbackDays]. A window under a day cannot contain a
  /// message: `SmsInboxReader.readBankMessages` asks for messages sent after
  /// `DateTime.now().subtract(lookback)`, so 0 is a zero-width window ending at
  /// now and a negative one reaches forward. Both come back empty, and an empty
  /// scan reads as a broken reader rather than as a bad setting.
  static const int minScanLookbackDays = 1;

  /// Highest accepted [scanLookbackDays]. Two years, matching the deliberately
  /// wide window `MisparsedAmountRepair` uses for its one-off pass — there is
  /// no reason for a routine scan to reach further back than the widest repair.
  static const int maxScanLookbackDays = 730;

  const UserPreferences({
    this.preferredCurrency = Currency.egp,
    this.locale = 'en_EG',
    this.firstDayOfBudgetMonth = 1,
    this.scanLookbackDays = 90,
    this.sweepTargetEnvelopeId,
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
  /// These values are restated in three other places that must stay in
  /// agreement:
  ///
  ///  1. the SQL `DEFAULT` clauses on the `user_preferences` CREATE TABLE in
  ///     `data/datasources/migrations.dart`, which `DatabaseProvider._onCreate`
  ///     executes;
  ///  2. the `DEFAULT` clauses on the `ALTER TABLE` statements in the same
  ///     file;
  ///  3. the per-column fallbacks in
  ///     `UserPreferencesRepositoryImpl._fromRow`, which stand in when a
  ///     column reads back NULL.
  ///
  /// Change one, change all four.
  ///
  /// There was a fifth: a sixteen-column `UPDATE` in
  /// `DatabaseProvider.deleteAllData` that assigned each default by hand.
  /// Every assignment restated its column's own `DEFAULT`, so it is now a
  /// DELETE and the seeding INSERT, which restates nothing. That is also what
  /// fixed `sweep_target_envelope_id` surviving "Erase All Data" — the UPDATE
  /// had simply never mentioned it.
  ///
  /// `test/unit/data/user_preferences_round_trip_test.dart` holds (1) against
  /// this factory on a real database, so those two can no longer drift in
  /// silence.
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
  ///
  /// This replaces fields verbatim and does not enforce ranges; call
  /// [normalized] (or go through a repository write, which does it for you) to
  /// bring a value such as `envelopeWarnPercent: 200` back into range.
  UserPreferences copyWith({
    Currency? preferredCurrency,
    String? locale,
    int? firstDayOfBudgetMonth,
    int? scanLookbackDays,
    String? sweepTargetEnvelopeId,
    bool? biometricLockEnabled,
    bool? requireAuthOnOpen,
    bool? hideAmountsInAppSwitcher,
    bool? genericNotifications,
    bool? onboardingCompleted,
    ThemeMode? themeMode,
    String? displayName,
    bool clearDisplayName = false,
    bool clearSweepTarget = false,
    bool? notifyEnvelopeThreshold,
    bool? notifySalary,
    bool? notifySummary,
    bool? notifyNeedsReview,
    int? envelopeWarnPercent,
  }) {
    assert(
      !(clearDisplayName && displayName != null),
      'clearDisplayName takes precedence, so the displayName passed alongside '
      'it would be dropped. Pass one or the other.',
    );
    assert(
      !(clearSweepTarget && sweepTargetEnvelopeId != null),
      'clearSweepTarget takes precedence, so the sweepTargetEnvelopeId passed '
      'alongside it would be dropped. Pass one or the other.',
    );

    return UserPreferences(
      preferredCurrency: preferredCurrency ?? this.preferredCurrency,
      locale: locale ?? this.locale,
      firstDayOfBudgetMonth: firstDayOfBudgetMonth ?? this.firstDayOfBudgetMonth,
      scanLookbackDays: scanLookbackDays ?? this.scanLookbackDays,
      sweepTargetEnvelopeId: clearSweepTarget
          ? null
          : (sweepTargetEnvelopeId ?? this.sweepTargetEnvelopeId),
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

  /// Whether [envelopeWarnPercent] sits inside the supported range.
  ///
  /// An instance can legitimately report false: a row written by an older
  /// build, or edited by hand, is read back verbatim so the bad value stays
  /// diagnosable instead of being silently rewritten on every read.
  bool get hasValidEnvelopeWarnPercent =>
      envelopeWarnPercent >= minEnvelopeWarnPercent &&
      envelopeWarnPercent <= maxEnvelopeWarnPercent;

  /// Returns an instance with [envelopeWarnPercent] clamped into range,
  /// copying every other field through untouched.
  ///
  /// This is the single enforcement point for the [envelopeWarnPercent]
  /// invariant, and repository writes apply it so the row that lands in the
  /// database and the entity handed back to the caller are the same thing.
  /// Returns `this` unchanged when nothing needs correcting.
  ///
  /// It is not a general validator. [firstDayOfBudgetMonth] is documented as
  /// 1-28 but is enforced nowhere, and [scanLookbackDays] is copied through
  /// untouched even though [minScanLookbackDays] and [maxScanLookbackDays]
  /// exist — declaring a range here does not mean this method applies it, and
  /// that pair is applied at the point of use instead. So widen this
  /// deliberately rather than assuming it already covers a newly added range.
  ///
  /// Unlike [copyWith] this preserves [updatedAt]: normalising is a repair of
  /// the value being written, not an edit the user made.
  ///
  /// A correction is silent. It fires at most once per bad row — the corrected
  /// value is what gets persisted, so the next read is already in range — but
  /// nothing currently observes it either, since callers of
  /// `UserPreferencesRepository.update` discard the returned entity. Logging
  /// here would mean importing `foundation` into the domain layer, so if a
  /// corrected row ever needs to be visible, log it at the repository write.
  UserPreferences normalized() {
    if (hasValidEnvelopeWarnPercent) return this;

    return UserPreferences(
      preferredCurrency: preferredCurrency,
      locale: locale,
      firstDayOfBudgetMonth: firstDayOfBudgetMonth,
      scanLookbackDays: scanLookbackDays,
      sweepTargetEnvelopeId: sweepTargetEnvelopeId,
      biometricLockEnabled: biometricLockEnabled,
      requireAuthOnOpen: requireAuthOnOpen,
      hideAmountsInAppSwitcher: hideAmountsInAppSwitcher,
      genericNotifications: genericNotifications,
      onboardingCompleted: onboardingCompleted,
      themeMode: themeMode,
      displayName: displayName,
      notifyEnvelopeThreshold: notifyEnvelopeThreshold,
      notifySalary: notifySalary,
      notifySummary: notifySummary,
      notifyNeedsReview: notifyNeedsReview,
      envelopeWarnPercent: envelopeWarnPercent.clamp(
        minEnvelopeWarnPercent,
        maxEnvelopeWarnPercent,
      ),
      updatedAt: updatedAt,
    );
  }

  @override
  List<Object?> get props => [
        preferredCurrency,
        locale,
        firstDayOfBudgetMonth,
        scanLookbackDays,
        sweepTargetEnvelopeId,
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
