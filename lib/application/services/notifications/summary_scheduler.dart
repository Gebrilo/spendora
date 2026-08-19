/// Registration of the two recurring summary notifications with the OS.
library;

import '../../../domain/entities/user_preferences.dart';
import 'app_notification.dart';
import 'notification_service.dart';

/// Registers — or clears — the weekly recap and the month-start reminder.
///
/// These are the only two alerts Spendora hands to the operating system ahead
/// of time. Every other notification is a reaction to something the app just
/// did (a transaction crossed an envelope threshold, an SMS turned out to be a
/// salary), so the app is by definition running when it fires. These two have
/// to arrive on a Thursday evening and on the first of the month whether or not
/// the user has opened Spendora in weeks, which means the OS alarm scheduler
/// has to know about them in advance.
///
/// ## The copy is fixed at registration time, and must stay static
///
/// `zonedSchedule` takes the title and body as strings *now* and Android
/// re-posts those same strings at every recurrence. There is no callback at
/// delivery, no chance to recompute anything, and no Dart code runs in between.
/// So a body reading "You spent E£1,240 this week" would freeze whatever the
/// figure happened to be on the day the schedule was registered and then repeat
/// that one stale number every Thursday for as long as the install lasts —
/// wrong every week but the first, and wrong in the most damaging way for a
/// budgeting app, because the user has no way to tell it is stale.
///
/// This is why no `InsightsService` is injected here, and why nobody should add
/// one. The live figures belong on `/insights` and `/envelopes` — the screens
/// these notifications open — where they are computed at the moment they are
/// read.
///
/// ## `genericNotifications` deliberately does not apply
///
/// The other two notification paths (`EnvelopeSpendSync.onAlert` and
/// `MessageIngestionService.onSalaryDetected`) consult
/// [UserPreferences.genericNotifications] before composing a body, because
/// theirs can name an amount or a merchant. This one cannot: by the paragraph
/// above the copy is a fixed string with no figures, no merchant and no
/// envelope name in it, so there is nothing for the privacy flag to redact and
/// no branch to write. Reading the flag here would suggest otherwise.
///
/// ## Policy stays with the caller
///
/// [reschedule] takes [UserPreferences] as an argument rather than reading a
/// repository, matching `EnvelopeSpendSync` and `MessageIngestionService`,
/// which take injected callbacks instead of reaching for preferences
/// themselves. The caller decides where the preferences came from and when they
/// changed.
///
/// ## Lifecycle
///
/// `LocalNotificationService` asserts that `init()` has completed before
/// `scheduleWeekly`, `scheduleMonthly` or `cancel` are called — without it the
/// Android channels do not exist and `tz.local` is still UTC, both of which
/// fail silently in release. Whoever calls [reschedule] in production must
/// therefore have awaited `NotificationService.init()` first, in the isolate
/// the call is made from.
class SummaryScheduler {
  /// Creates a scheduler that registers through [notifications].
  const SummaryScheduler(this.notifications);

  /// Delivery boundary the schedules are registered with.
  final NotificationService notifications;

  /// Weekday the weekly recap lands on: Thursday, `DateTime.thursday`.
  ///
  /// Thursday evening is the seam between two spending weeks *in Egypt*, which
  /// is the market this app targets — EGP amounts, an `en_EG` locale, and CIB
  /// bank-message parsing. The Egyptian weekend is Friday and Saturday and the
  /// working week runs Sunday to Thursday, so a recap sent Thursday evening
  /// looks back on a week that has finished.
  ///
  /// Sunday, the obvious choice for a Western week, would land at the end of
  /// the first working day of a *new* week here, and "where your money went
  /// this week" would read as the week just starting — the opposite of what is
  /// meant. Revisit this if the app is ever localised beyond Egypt.
  static const int _weeklyWeekday = DateTime.thursday;

  /// Local hour the weekly recap lands at: 18:00.
  static const int _weeklyHour = 18;

  /// Day of the month the allocation reminder lands on.
  ///
  /// Day 1 is not merely a natural choice, it is the *safe* one. As
  /// `nextMonthlyInstance` documents, Android's monthly recurrence matches the
  /// day-of-month of the anchor date it was originally handed and never
  /// re-derives it, so any day above 28 either sticks at a value clamped by a
  /// short month or skips February entirely. Day 1 exists in every month, so
  /// neither failure mode can arise.
  ///
  /// Neither the day nor the hours above are exposed as parameters. There is no
  /// user-facing setting for them, and a parameter would invite a caller to
  /// pass 31 and inherit the recurrence bug described above. If one is ever
  /// added, it must be restricted to 1-28.
  static const int _monthStartDay = 1;

  /// Local hour the allocation reminder lands at: 09:00.
  static const int _monthStartHour = 9;

  /// The weekly recap. Static copy — see the class doc.
  static const AppNotification _weeklySummary = AppNotification(
    id: weeklySummaryNotificationId,
    channel: NotificationChannelId.summaries,
    title: 'Your weekly summary',
    body: 'See where your money went this week.',
    deepLink: '/insights',
  );

  /// The month-start allocation reminder. Static copy — see the class doc.
  static const AppNotification _monthStartSummary = AppNotification(
    id: monthStartSummaryNotificationId,
    channel: NotificationChannelId.summaries,
    title: 'New budget month',
    body: 'Allocate your envelopes for the month ahead.',
    deepLink: '/envelopes',
  );

  /// Cancels and re-registers the scheduled summaries to match [preferences].
  ///
  /// Both ids are cancelled first, on every call and in both directions. That
  /// is what makes this idempotent: calling it twice leaves two live schedules
  /// rather than four, and turning [UserPreferences.notifySummary] off leaves
  /// nothing registered that could still fire days later. Cancelling an id the
  /// OS knows nothing about is a no-op, so the unconditional cancel costs
  /// nothing on a first run.
  Future<void> reschedule(UserPreferences preferences) async {
    await notifications.cancel(weeklySummaryNotificationId);
    await notifications.cancel(monthStartSummaryNotificationId);

    if (!preferences.notifySummary) return;

    await notifications.scheduleWeekly(
      _weeklySummary,
      weekday: _weeklyWeekday,
      hour: _weeklyHour,
    );
    await notifications.scheduleMonthly(
      _monthStartSummary,
      dayOfMonth: _monthStartDay,
      hour: _monthStartHour,
    );
  }
}
