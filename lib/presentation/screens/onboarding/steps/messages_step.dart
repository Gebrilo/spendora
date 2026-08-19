import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../application/providers/message_ingestion_providers.dart';
import '../../../../application/services/message_ingestion/sms_permission_service.dart';
import '../../../../core/theme/spacing.dart';

/// Third onboarding step: how bank messages reach Spendora.
///
/// ## Two genuinely different platforms, not one screen with a flag
///
/// Android can read the SMS inbox with the user's permission. iOS cannot, at
/// all, by any means — so the iOS branch is not the Android screen with the
/// button hidden, it is a different explanation of a different mechanism (the
/// share extension). Showing a grant button there would offer something the OS
/// will never deliver.
///
/// ## Nothing here blocks
///
/// The permission is a convenience: pasting or sharing a message works without
/// it, and so does typing a transaction by hand. Every path off this step
/// advances, including a flat refusal.
class MessagesStep extends ConsumerStatefulWidget {
  const MessagesStep({super.key, required this.onContinue});

  /// Advances the container to the next step.
  final VoidCallback onContinue;

  @override
  ConsumerState<MessagesStep> createState() => _MessagesStepState();
}

class _MessagesStepState extends ConsumerState<MessagesStep> {
  /// The last status read from the platform, or null before the first read.
  ///
  /// Stays null forever on iOS: the check is never made there, because
  /// `SmsPermissionService` would only answer `notSupported` and that branch of
  /// the UI does not consult it.
  SmsPermissionStatus? _status;

  bool _requesting = false;

  @override
  void initState() {
    super.initState();
    if (!ref.read(isIosProvider)) {
      unawaited(_refreshStatus());
    }
  }

  Future<void> _refreshStatus() async {
    final SmsPermissionStatus status =
        await ref.read(smsPermissionServiceProvider).checkPermission();
    if (!mounted) return;
    setState(() => _status = status);
  }

  Future<void> _grant() async {
    if (_requesting) return;
    setState(() => _requesting = true);

    final SmsPermissionStatus status =
        await ref.read(smsPermissionServiceProvider).requestPermission();
    if (!mounted) return;
    // No branch advances by itself, granted included. The page has an answer
    // for every outcome — the confirmation note, or the copy explaining what a
    // denial means — and moving on the instant the system dialog dismisses
    // replaces that answer with a different page before it can be read. It
    // also means the tap that dismissed the dialog is the last thing the user
    // did before the screen changed, which reads as the app reacting to a
    // mis-hit. `_canAsk` turns the grant button into `Continue` once the answer
    // is in, so leaving is still one tap, on their own timing.
    setState(() {
      _status = status;
      _requesting = false;
    });
  }

  /// Whether asking would actually put a dialog in front of the user.
  ///
  /// `permanentlyDenied` is the case worth spelling out: on Android the request
  /// returns immediately with no dialog and no way for the app to tell the
  /// difference from the outside, so a button there is a dead end.
  ///
  /// A null status — the check has not answered yet — counts as askable so the
  /// button is right on the first frame. A fresh install is by far the common
  /// case, and offering the grant and then withdrawing it a frame later reads
  /// worse than the rare swap to Continue on an already-granted device.
  bool get _canAsk =>
      _status == null ||
      _status == SmsPermissionStatus.denied ||
      _status == SmsPermissionStatus.unknown;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bool isIos = ref.watch(isIosProvider);

    return SingleChildScrollView(
      padding: const EdgeInsets.all(Spacing.screenPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: Spacing.xxl),
          Icon(
            Icons.sms_outlined,
            size: Spacing.sectionLg,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(height: Spacing.xxl),
          Text(
            isIos ? 'Share your bank messages' : 'Read your bank messages',
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineSmall,
          ),
          const SizedBox(height: Spacing.md),
          Text(
            isIos
                ? 'iOS does not let any app read your messages. Instead, open '
                    'a bank message in Messages, tap Share, and choose '
                    'Spendora. The message is parsed on this device and turned '
                    'into a transaction for you to confirm.'
                : 'Spendora can turn bank SMS into transactions for you. Every '
                    'message is parsed on this device, the text is never '
                    'uploaded and never stored — only the amount, merchant and '
                    'date end up in your budget.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (!isIos && _status != null) ...[
            const SizedBox(height: Spacing.lg),
            _StatusNote(status: _status!),
          ],
          const SizedBox(height: Spacing.section),
          if (isIos || !_canAsk)
            FilledButton(
              onPressed: widget.onContinue,
              child: const Text('Continue'),
            )
          else ...[
            FilledButton(
              onPressed: _requesting ? null : _grant,
              child: const Text('Grant SMS access'),
            ),
            const SizedBox(height: Spacing.sm),
            TextButton(
              onPressed: widget.onContinue,
              child: const Text('Skip for now'),
            ),
          ],
          const SizedBox(height: Spacing.lg),
        ],
      ),
    );
  }
}

/// What the current permission status means, in the user's terms.
class _StatusNote extends StatelessWidget {
  const _StatusNote({required this.status});

  final SmsPermissionStatus status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    final (IconData icon, String message)? note = switch (status) {
      // Phrased for both readings of it: the user who arrives already granted,
      // and the user who granted a second ago and is being told it worked.
      SmsPermissionStatus.granted => (
          Icons.check_circle_outline,
          'SMS access is granted. Nothing more to do here.',
        ),
      SmsPermissionStatus.permanentlyDenied => (
          Icons.info_outline,
          'SMS access is blocked for Spendora, and asking again will not '
              'prompt you. Turn it on under Settings if you change your mind — '
              'sharing or pasting a message works either way.',
        ),
      SmsPermissionStatus.notSupported => (
          Icons.info_outline,
          'This device cannot read SMS. You can still share or paste a bank '
              'message into Spendora.',
        ),
      SmsPermissionStatus.denied || SmsPermissionStatus.unknown => null,
    };

    if (note == null) return const SizedBox.shrink();

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(note.$1, size: Spacing.xl, color: theme.colorScheme.primary),
        const SizedBox(width: Spacing.sm),
        Expanded(
          child: Text(
            note.$2,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}
