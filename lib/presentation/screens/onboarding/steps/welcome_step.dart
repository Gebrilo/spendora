import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../application/providers/preferences_providers.dart';
import '../../../../core/theme/spacing.dart';
import '../../../widgets/spendora_logo.dart';

/// First onboarding step: what Spendora is, and an optional name to greet by.
///
/// The name is genuinely optional and the button never blocks on it — asking a
/// stranger for their name before showing them anything is the sort of friction
/// that loses first-run users, and Task 19's greeting already has a nameless
/// fallback. So the field is an invitation, not a gate.
class WelcomeStep extends ConsumerStatefulWidget {
  const WelcomeStep({super.key, required this.onContinue});

  /// Advances the container to the next step.
  final VoidCallback onContinue;

  @override
  ConsumerState<WelcomeStep> createState() => _WelcomeStepState();
}

class _WelcomeStepState extends ConsumerState<WelcomeStep> {
  final TextEditingController _nameController = TextEditingController();

  /// Guards against a second tap while the write is in flight. Without it a
  /// double tap would advance twice, skipping the envelopes step entirely.
  bool _saving = false;

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _continue() async {
    if (_saving) return;
    setState(() => _saving = true);

    // The raw text goes through untrimmed on purpose:
    // `PreferencesActions.setDisplayName` already trims and reads blank or
    // whitespace-only input as "clear the name". Repeating that here would give
    // the rule two homes that could drift apart.
    try {
      await ref
          .read(preferencesActionsProvider)
          .setDisplayName(_nameController.text);
    } catch (_) {
      // A name that would not save is not worth stranding anyone over: the
      // greeting simply falls back to its nameless form. Every later step, and
      // completion itself, is unaffected.
    }

    if (!mounted) return;
    setState(() => _saving = false);
    widget.onContinue();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return SingleChildScrollView(
      padding: const EdgeInsets.all(Spacing.screenPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: Spacing.section),
          // Centred because this Column stretches its children.
          const Center(child: SpendoraLogo(size: 72)),
          const SizedBox(height: Spacing.xxl),
          Text(
            'Welcome to Spendora',
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineSmall,
          ),
          const SizedBox(height: Spacing.md),
          Text(
            'Give every pound a job. Split your month into envelopes and '
            'spend from them. Your budget stays on this device, nothing is '
            'uploaded, and there is no account to create.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: Spacing.section),
          TextFormField(
            controller: _nameController,
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.done,
            // Done closes the keyboard, it does not advance. Plenty of people
            // press it for no reason beyond getting the keyboard out of the
            // way, and answering that by skipping to step 2 moves them past a
            // page they were still reading. `Get started` is right underneath
            // and visible the moment the keyboard drops, so the deliberate
            // version of the gesture costs one tap; the accidental version
            // costs nothing at all.
            onFieldSubmitted: (_) => FocusScope.of(context).unfocus(),
            decoration: const InputDecoration(
              labelText: 'Your name (optional)',
              helperText: 'Only used to greet you on this device.',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: Spacing.xxl),
          FilledButton(
            onPressed: _saving ? null : _continue,
            child: const Text('Get started'),
          ),
        ],
      ),
    );
  }
}
