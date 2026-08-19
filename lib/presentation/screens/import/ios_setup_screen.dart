import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../application/services/message_ingestion/ios_message_source.dart';
import '../../../core/theme/spacing.dart';

/// Screen that guides iOS users through setting up Shortcuts automation.
class IosSetupScreen extends ConsumerWidget {
  const IosSetupScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);

    if (!Platform.isIOS) {
      return Scaffold(
        appBar: AppBar(title: const Text('iOS Setup')),
        body: const Center(
          child: Text('This screen is only available on iOS'),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Setup Bank Import'),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(Spacing.screenPadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _IntroSection(),
            const SizedBox(height: Spacing.xl),
            _ShortcutsSetupSection(),
            const SizedBox(height: Spacing.xl),
            _ManualImportSection(),
            const SizedBox(height: Spacing.xl),
            _TroubleshootingSection(),
            const SizedBox(height: 100),
          ],
        ),
      ),
    );
  }
}

class _IntroSection extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Card(
      color: theme.colorScheme.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(Spacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.info_outline,
                  color: theme.colorScheme.onPrimaryContainer,
                ),
                const SizedBox(width: Spacing.sm),
                Text(
                  'About iOS Import',
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: theme.colorScheme.onPrimaryContainer,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: Spacing.md),
            Text(
              'Unlike Android, iOS doesn\'t allow apps to read SMS messages directly. '
              'Instead, you can use one of two methods to import bank messages:',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onPrimaryContainer,
              ),
            ),
            const SizedBox(height: Spacing.md),
            _BulletPoint(
              text: 'Shortcuts Automation - Automatically trigger when you receive bank SMS',
              color: theme.colorScheme.onPrimaryContainer,
            ),
            _BulletPoint(
              text: 'Share Sheet - Manually share messages from the Messages app',
              color: theme.colorScheme.onPrimaryContainer,
            ),
          ],
        ),
      ),
    );
  }
}

class _ShortcutsSetupSection extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: theme.colorScheme.primary.withOpacity(0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(
                Icons.auto_awesome,
                color: theme.colorScheme.primary,
              ),
            ),
            const SizedBox(width: Spacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Shortcuts Automation',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    'Recommended - Automatic import',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.primary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: Spacing.md),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(Spacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _SetupStep(
                  number: 1,
                  title: 'Open Shortcuts App',
                  description: 'Tap the button below or find Shortcuts in your apps',
                ),
                _SetupStep(
                  number: 2,
                  title: 'Go to Automation Tab',
                  description: 'Tap "Automation" at the bottom of the screen',
                ),
                _SetupStep(
                  number: 3,
                  title: 'Create New Automation',
                  description: 'Tap the + button in the top right corner',
                ),
                _SetupStep(
                  number: 4,
                  title: 'Select "Message"',
                  description: 'Choose "Message" as the trigger type',
                ),
                _SetupStep(
                  number: 5,
                  title: 'Configure Sender',
                  description: 'Set "Sender Contains" to your bank name (e.g., "CIB")',
                ),
                _SetupStep(
                  number: 6,
                  title: 'Add Actions',
                  description: 'Add "Get Text from Input" then "Open URL" with spendora://import',
                ),
                _SetupStep(
                  number: 7,
                  title: 'Save & Enable',
                  description: 'Tap Done and make sure the automation is enabled',
                  isLast: true,
                ),
                const SizedBox(height: Spacing.md),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: () {
                      // Open Shortcuts app
                      IosMessageSource().openSettings();
                    },
                    icon: const Icon(Icons.open_in_new),
                    label: const Text('Open Shortcuts App'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _ManualImportSection extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: theme.colorScheme.secondary.withOpacity(0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(
                Icons.share,
                color: theme.colorScheme.secondary,
              ),
            ),
            const SizedBox(width: Spacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Share Sheet Import',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    'Alternative - Manual import',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: Spacing.md),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(Spacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _SetupStep(
                  number: 1,
                  title: 'Open Messages',
                  description: 'Find the bank SMS you want to import',
                ),
                _SetupStep(
                  number: 2,
                  title: 'Select Message',
                  description: 'Long-press on the message bubble',
                ),
                _SetupStep(
                  number: 3,
                  title: 'Tap More',
                  description: 'Select "More..." from the menu',
                ),
                _SetupStep(
                  number: 4,
                  title: 'Forward',
                  description: 'Tap the forward arrow at the bottom',
                ),
                _SetupStep(
                  number: 5,
                  title: 'Share to Spendora',
                  description: 'Tap Share and select "Import to Spendora"',
                  isLast: true,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _TroubleshootingSection extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Troubleshooting',
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: Spacing.md),
        Card(
          color: theme.colorScheme.surfaceContainerHighest.withOpacity(0.5),
          child: Padding(
            padding: const EdgeInsets.all(Spacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _TroubleshootItem(
                  question: 'Spendora doesn\'t appear in Share Sheet?',
                  answer: 'Make sure you\'re sharing text, not an image. '
                      'You may need to scroll the app row to find Spendora.',
                ),
                const Divider(),
                _TroubleshootItem(
                  question: 'Automation not triggering?',
                  answer: 'Check that the automation is enabled in Shortcuts. '
                      'Also verify the sender name matches exactly.',
                ),
                const Divider(),
                _TroubleshootItem(
                  question: 'Message not being parsed?',
                  answer: 'Currently only CIB bank messages are supported. '
                      'Make sure the message is a transaction notification.',
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _BulletPoint extends StatelessWidget {
  final String text;
  final Color color;

  const _BulletPoint({required this.text, required this.color});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
              ),
            ),
          ),
          const SizedBox(width: Spacing.sm),
          Expanded(
            child: Text(
              text,
              style: TextStyle(color: color),
            ),
          ),
        ],
      ),
    );
  }
}

class _SetupStep extends StatelessWidget {
  final int number;
  final String title;
  final String description;
  final bool isLast;

  const _SetupStep({
    required this.number,
    required this.title,
    required this.description,
    this.isLast = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      padding: EdgeInsets.only(bottom: isLast ? 0 : Spacing.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: theme.colorScheme.primary,
              shape: BoxShape.circle,
            ),
            alignment: Alignment.center,
            child: Text(
              '$number',
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: Spacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  description,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TroubleshootItem extends StatelessWidget {
  final String question;
  final String answer;

  const _TroubleshootItem({
    required this.question,
    required this.answer,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Spacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            question,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            answer,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
