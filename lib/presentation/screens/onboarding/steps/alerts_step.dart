import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../application/providers/notification_providers.dart';
import '../../../../application/providers/preferences_providers.dart';
import '../../../../application/services/notifications/notification_service.dart';
import '../../../../core/theme/spacing.dart';
import '../../../../domain/entities/user_preferences.dart';

/// Final onboarding step: which alerts to send, and asking the OS if it may.
///
/// ## This is the only place notification permission is ever requested
///
/// Nothing else in the app calls [NotificationService.requestPermission], and
/// on Android 13+ that omission is invisible rather than loud: every post to a
/// channel the user has not permitted is discarded by the system with no
/// exception, no callback and nothing in a log. The whole notification
/// subsystem — budget alerts, salary detection, the needs-review nudge, both
/// summaries — would appear wired and working and simply never make a sound.
/// So the request lives here, on the last step, where the user has just been
/// told what the alerts are for.
///
/// ## Refusal is not an error
///
/// A denied permission, a request that throws on some unusual OS build, or one
/// that never answers at all, is handled by doing nothing about it: the
/// preferences are still recorded, no message is shown, and onboarding
/// completes. Someone who says no to
/// notifications has said no to notifications, not to the budgeting app, and
/// stranding them on the last page over it would be the worse failure.
///
/// ## The scheduler is not called from here
///
/// It looks like a gap, and it is not: the container's `_complete` calls
/// `PreferencesActions.completeOnboarding`, which invalidates
/// `userPreferencesProvider`, and `notificationStartupProvider` listens to that
/// provider and reschedules the summaries on every change. Adding an explicit
/// `SummaryScheduler.reschedule` here would register the two alarms twice.
class AlertsStep extends ConsumerStatefulWidget {
  const AlertsStep({super.key, required this.onContinue});

  /// Finishes onboarding — this is the last step, so this is completion.
  final VoidCallback onContinue;

  /// Keys for the five switches, so widget tests can flip one without matching
  /// on copy that is free to change.
  static const Key thresholdKey = ValueKey<String>('alert-threshold');
  static const Key salaryKey = ValueKey<String>('alert-salary');
  static const Key summaryKey = ValueKey<String>('alert-summary');
  static const Key needsReviewKey = ValueKey<String>('alert-needs-review');
  static const Key genericKey = ValueKey<String>('alert-generic');

  @override
  ConsumerState<AlertsStep> createState() => _AlertsStepState();
}

class _AlertsStepState extends ConsumerState<AlertsStep> {
  /// Seeded from the stored preferences if they have already loaded, and from
  /// the defaults otherwise.
  ///
  /// Onboarding runs against a freshly created preferences row, so the two are
  /// the same value in practice; reading the loaded row first is what keeps
  /// that true if the flow is ever re-entered after a reset.
  late final UserPreferences _initial =
      ref.read(userPreferencesProvider).valueOrNull ??
      UserPreferences.defaults();

  late bool _threshold = _initial.notifyEnvelopeThreshold;
  late bool _salary = _initial.notifySalary;
  late bool _summary = _initial.notifySummary;
  late bool _needsReview = _initial.notifyNeedsReview;
  late bool _generic = _initial.genericNotifications;

  bool _finishing = false;

  Future<void> _finish() async {
    if (_finishing) return;
    setState(() => _finishing = true);

    // All five are written, not only the ones that changed. Each setter is a
    // read-modify-write of a single row, so the saving is negligible, and
    // writing the whole screen makes the stored state exactly what the user was
    // looking at when they tapped Finish.
    try {
      final PreferencesActions preferences = ref.read(
        preferencesActionsProvider,
      );
      await preferences.setNotifyEnvelopeThreshold(enabled: _threshold);
      await preferences.setNotifySalary(enabled: _salary);
      await preferences.setNotifySummary(enabled: _summary);
      await preferences.setNotifyNeedsReview(enabled: _needsReview);
      await preferences.setGenericNotifications(enabled: _generic);
    } catch (error, stackTrace) {
      // Said out loud rather than swallowed, because the symptom otherwise is
      // "my toggles reset themselves" with nothing to go on. Still not fatal:
      // Settings can set them again, and completion matters more.
      debugPrint('Spendora: could not save alert preferences: $error');
      debugPrintStack(stackTrace: stackTrace);
    }

    await _requestPermission();

    if (!mounted) return;
    setState(() => _finishing = false);
    widget.onContinue();
  }

  /// How long the platform gets before onboarding stops waiting on it.
  ///
  /// Generous, because a system permission dialog is a thing the user can sit
  /// and think in front of. It is not there for the slow case, it is there for
  /// the case where the plugin never calls back at all — which some OEM builds
  /// do. Without a ceiling `_finishing` never clears, `Finish` stays disabled,
  /// and the user is stranded on the last page of onboarding: exactly the
  /// failure the rest of this step is written to prevent. The existing catch
  /// does not help, because a hang is not a throw.
  static const Duration _permissionTimeout = Duration(seconds: 30);

  Future<void> _requestPermission() async {
    try {
      // `readyNotificationServiceProvider`, never the raw one: its future *is*
      // the `init()` call, and asking an uninitialized `LocalNotificationService`
      // for anything fails silently in release and trips an assert in debug.
      // Being the `init()` call is also why it gets the same ceiling; it times
      // out into the catch below, which is where a failed init already lands.
      final NotificationService service = await ref
          .read(readyNotificationServiceProvider.future)
          .timeout(_permissionTimeout);

      // The answer is deliberately not inspected, and a timeout answers `false`
      // rather than throwing for the same reason: there is nothing to do about
      // a refusal beyond what the app already does, and treating it as a
      // failure is exactly the trap this step exists to avoid.
      await service.requestPermission().timeout(
        _permissionTimeout,
        onTimeout: () => false,
      );
    } catch (error, stackTrace) {
      // `requestPermission` is documented never to throw, but `init()` can, and
      // a plugin can surprise us on an OEM build. Whatever happened, it must
      // not leave the user stuck on the last page of onboarding.
      debugPrint('Spendora: notification permission request failed: $error');
      debugPrintStack(stackTrace: stackTrace);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Spacing.screenPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: Spacing.lg),
            child: Text(
              'Choose your alerts',
              style: theme.textTheme.headlineSmall,
            ),
          ),
          const SizedBox(height: Spacing.sm),
          Text(
            'Spendora will ask your phone for permission to notify you. You '
            'can change any of this later in Settings.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: Spacing.md),
          Expanded(
            child: ListView(
              children: [
                _AlertSwitch(
                  switchKey: AlertsStep.thresholdKey,
                  title: 'Envelope running low',
                  subtitle: 'When an envelope nears or passes its budget.',
                  value: _threshold,
                  onChanged: (value) => setState(() => _threshold = value),
                ),
                _AlertSwitch(
                  switchKey: AlertsStep.salaryKey,
                  title: 'Salary received',
                  subtitle: 'When your salary lands, so you can allocate it.',
                  value: _salary,
                  onChanged: (value) => setState(() => _salary = value),
                ),
                _AlertSwitch(
                  switchKey: AlertsStep.summaryKey,
                  title: 'Weekly and monthly summaries',
                  subtitle: 'A recap on Thursday evening and at month start.',
                  value: _summary,
                  onChanged: (value) => setState(() => _summary = value),
                ),
                _AlertSwitch(
                  switchKey: AlertsStep.needsReviewKey,
                  title: 'Transactions to review',
                  subtitle: 'When an imported message needs your confirmation.',
                  value: _needsReview,
                  onChanged: (value) => setState(() => _needsReview = value),
                ),
                const Divider(height: Spacing.xxl),
                _AlertSwitch(
                  switchKey: AlertsStep.genericKey,
                  title: 'Hide details in notifications',
                  subtitle:
                      'Keep amounts and merchant names off the lock '
                      'screen. Alerts still tell you to look, just not what at.',
                  value: _generic,
                  onChanged: (value) => setState(() => _generic = value),
                ),
              ],
            ),
          ),
          const SizedBox(height: Spacing.md),
          FilledButton(
            onPressed: _finishing ? null : _finish,
            child: const Text('Finish'),
          ),
          const SizedBox(height: Spacing.lg),
        ],
      ),
    );
  }
}

/// One labelled switch.
class _AlertSwitch extends StatelessWidget {
  const _AlertSwitch({
    required this.switchKey,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final Key switchKey;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      key: switchKey,
      value: value,
      onChanged: onChanged,
      title: Text(title),
      subtitle: Text(subtitle),
      contentPadding: EdgeInsets.zero,
    );
  }
}
