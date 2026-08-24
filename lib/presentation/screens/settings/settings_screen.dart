import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../application/providers/providers.dart';
import '../../../application/services/message_ingestion/message_ingestion.dart';
import '../../../core/theme/spacing.dart';
import '../../../domain/entities/user_preferences.dart';
import '../../navigation/app_router.dart';
import 'accounts_screen.dart';
import 'rules_screen.dart';

/// Settings screen.
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    // Toggles reflect stored preferences; they are disabled until loaded so
    // a tap can never write against a stale value.
    final preferences = ref.watch(userPreferencesProvider).valueOrNull;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
      ),
      body: ListView(
        children: [
          _SettingsSection(
            title: 'Account',
            children: [
              _SettingsTile(
                icon: Icons.person_outline,
                title: 'Your Name',
                // The onboarding step framed the name as optional, so "not
                // set" has to read as a normal state here rather than as
                // something missing.
                subtitle: preferences?.displayName ?? 'Not set',
                onTap: preferences == null
                    ? null
                    : () => _editDisplayName(
                          context,
                          ref,
                          preferences.displayName,
                        ),
              ),
              _SettingsTile(
                icon: Icons.account_balance,
                title: 'Bank Accounts',
                subtitle: 'Manage your accounts',
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const AccountsScreen()),
                ),
              ),
              _SettingsTile(
                icon: Icons.category,
                title: 'Categories',
                subtitle: 'Customize envelope categories',
                onTap: () => context.go(AppRoutes.envelopes),
              ),
            ],
          ),
          _SettingsSection(
            title: 'Budget cycle',
            children: [
              _SettingsTile(
                icon: Icons.event_repeat_outlined,
                title: 'Cycle starts on',
                // Spelled out rather than shown as a bare number, because "1"
                // and "the 1st" read very differently next to a date.
                subtitle: preferences == null
                    ? 'Loading...'
                    : _cycleDayLabel(preferences.firstDayOfBudgetMonth),
                onTap: preferences == null
                    ? null
                    : () => _pickCycleDay(context, ref, preferences.firstDayOfBudgetMonth),
              ),
              _SweepTargetTile(preferences: preferences),
            ],
          ),
          _SettingsSection(
            title: 'Transactions',
            children: [
              _SettingsTile(
                icon: Icons.sms,
                title: 'Bank Messages',
                subtitle: 'Import and configure message parsing',
                onTap: () {
                  context.push(AppRoutes.importMessages);
                },
              ),
              _SettingsTile(
                icon: Icons.rule,
                title: 'Categorization Rules',
                subtitle: 'Manage merchant rules',
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const RulesScreen()),
                ),
              ),
              _SettingsTile(
                icon: Icons.currency_exchange,
                title: 'Recheck imported amounts',
                subtitle: 'Fix foreign-currency bills read as EGP',
                onTap: () => _repairAmounts(context, ref),
              ),
            ],
          ),
          _SettingsSection(
            title: 'Security & Privacy',
            children: [
              _SettingsTile(
                icon: Icons.fingerprint,
                title: 'App Lock',
                subtitle: 'Require biometric to open',
                trailing: Switch(
                  value: preferences?.biometricLockEnabled ?? false,
                  onChanged: preferences == null
                      ? null
                      : (value) => ref
                          .read(preferencesActionsProvider)
                          .setBiometricLock(enabled: value),
                ),
              ),
              _SettingsTile(
                icon: Icons.visibility_off,
                title: 'Hide Amounts',
                subtitle: 'In app switcher',
                trailing: Switch(
                  value: preferences?.hideAmountsInAppSwitcher ?? true,
                  onChanged: preferences == null
                      ? null
                      : (value) => ref
                          .read(preferencesActionsProvider)
                          .setHideAmounts(enabled: value),
                ),
              ),
            ],
          ),
          _SettingsSection(
            title: 'Data',
            children: [
              _SettingsTile(
                icon: Icons.backup,
                title: 'Export Backup',
                subtitle: 'Encrypted backup file',
                onTap: () => _notImplemented(context, 'Export backup'),
              ),
              _SettingsTile(
                icon: Icons.restore,
                title: 'Import Backup',
                subtitle: 'Restore from backup',
                onTap: () => _notImplemented(context, 'Import backup'),
              ),
              _SettingsTile(
                icon: Icons.delete_forever,
                title: 'Erase All Data',
                subtitle: 'Delete all financial data',
                textColor: theme.colorScheme.error,
                onTap: () => _eraseAllData(context, ref),
              ),
            ],
          ),
          // Debug builds only: lets the app be viewed with realistic content.
          if (kDebugMode)
            _SettingsSection(
              title: 'Developer',
              children: [
                _SettingsTile(
                  icon: Icons.science_outlined,
                  title: 'Load Demo Data',
                  subtitle: 'Replaces all data with a sample month',
                  onTap: () => _loadDemoData(context, ref),
                ),
              ],
            ),
          _SettingsSection(
            title: 'About',
            children: [
              _SettingsTile(
                icon: Icons.info_outline,
                title: 'About Spendora',
                subtitle: 'Version 1.0.0',
                onTap: () => _showAbout(context),
              ),
              _SettingsTile(
                icon: Icons.privacy_tip_outlined,
                title: 'Privacy Policy',
                subtitle: 'Your data stays on your device',
                onTap: () => _showPrivacy(context),
              ),
            ],
          ),
          const SizedBox(height: 100),
        ],
      ),
    );
  }

  /// Changes or clears the name the home screen greets the user by.
  ///
  /// A name picked in a hurry during onboarding should not be permanent, so
  /// clearing is a first-class outcome rather than a separate destructive
  /// action: submitting the field empty stores null and the greeting drops
  /// back to its nameless form.
  ///
  /// That makes this the one row whose dialog result cannot be a plain bool.
  /// Cancelling and submitting an empty field are different intents that both
  /// look like "nothing entered", so cancel pops null and Save pops the text —
  /// including the empty string.
  Future<void> _editDisplayName(
    BuildContext context,
    WidgetRef ref,
    String? current,
  ) async {
    final submitted = await showDialog<String>(
      context: context,
      builder: (_) => _DisplayNameDialog(initialName: current),
    );

    if (submitted == null) return;

    // Passed untrimmed on purpose: `setDisplayName` trims and reads blank as
    // "clear the name", the same contract the onboarding step relies on.
    await ref.read(preferencesActionsProvider).setDisplayName(submitted);
  }

  /// Explains a Data feature that is not built yet rather than doing nothing.
  void _notImplemented(BuildContext context, String feature) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('$feature is not available yet')),
    );
  }

  /// Deletes every account, envelope, and transaction after confirmation.
  ///
  /// The encryption key and the database file are left in place: only the
  /// rows are removed, so the app keeps working on the same database.
  Future<void> _eraseAllData(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Erase all data?'),
        content: const Text(
          'Every account, envelope, and transaction is permanently deleted. '
          'This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Erase everything'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;
    // The confirm dialog is an await, so this screen may be gone by the time
    // it resolves - a notification tap routes elsewhere while it is open, for
    // one. Reading ScaffoldMessenger off a dead context throws.
    if (!context.mounted) return;

    final messenger = ScaffoldMessenger.of(context);

    try {
      await ref.read(databaseProvider).deleteAllData();
      _refreshEverything(ref);
      messenger.showSnackBar(
        const SnackBar(content: Text('All data erased')),
      );
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text('Could not erase data: $error')),
      );
    }
  }

  void _showAbout(BuildContext context) {
    showAboutDialog(
      context: context,
      applicationName: 'Spendora',
      applicationVersion: '1.0.0',
      applicationLegalese: 'Envelope budgeting that stays on your device.',
      children: const [
        SizedBox(height: 16),
        Text(
          'Spendora tracks your spending by parsing bank messages locally. '
          'No account, no cloud sync, no analytics.',
        ),
      ],
    );
  }

  void _showPrivacy(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Your data stays on your device'),
        content: const SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('• The database is encrypted with SQLCipher.'),
              SizedBox(height: 8),
              Text('• The key is held in the Android Keystore / iOS Keychain.'),
              SizedBox(height: 8),
              Text('• Bank messages are parsed on-device.'),
              SizedBox(height: 8),
              Text('• No cloud sync, analytics, advertising, or telemetry.'),
              SizedBox(height: 8),
              Text('• No account is required to use the app.'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  /// Refreshes every provider that reads persisted data.
  ///
  /// The list itself lives in `refreshPersistedData`, which Home's
  /// pull-to-refresh and a finished SMS scan also go through: one list, so a
  /// provider added to the app cannot be refreshed on one path and left stale
  /// on another.
  void _refreshEverything(WidgetRef ref) {
    refreshPersistedData(ref.invalidate);
  }

  /// Re-reads the bank messages behind imported transactions and corrects any
  /// amount that was stored wrong.
  ///
  /// Behind a confirmation because it writes to transactions the user may have
  /// filed and categorised, even though it only ever changes the figure that was
  /// wrong. The dialog says what will change and what will not, because "fix my
  /// amounts" is not a thing anyone should have to take on trust.
  ///
  /// Needs the SMS inbox: the message bodies are not stored, so with no inbox to
  /// read there is nothing to compare against. Checked up front so the user gets
  /// told that rather than a report of zero.
  Future<void> _repairAmounts(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);

    if (!await ref.read(smsEnabledProvider.future)) {
      if (!context.mounted) return;
      messenger.showSnackBar(
        const SnackBar(
          content: Text(
            'Reading bank messages is off, so there is nothing to check '
            'against. Turn it on under Bank Messages first.',
          ),
        ),
      );
      return;
    }

    if (!context.mounted) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Recheck imported amounts?'),
        content: const Text(
          'A bill charged in a foreign currency used to be imported with the '
          'wrong figure — usually your card limit. This reads those bank '
          'messages again and corrects the amounts.\\n\\n'
          'Your envelopes, notes and categories are kept, and anything you '
          'have already corrected by hand is left alone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Recheck'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;
    // See the note in the erase handler: the confirm dialog is an await.
    if (!context.mounted) return;

    try {
      final result = await ref.read(misparsedAmountRepairProvider).run(
            ref.read(smsInboxReaderProvider),
          );

      // Only when something moved. Invalidating on a no-op would throw away
      // every cached read to display "nothing to fix".
      if (result.changedAnything) _refreshEverything(ref);

      messenger.showSnackBar(
        SnackBar(content: Text(_repairSummary(result))),
      );
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text('Could not recheck amounts: $error')),
      );
    }
  }

  /// The repair result as a sentence.
  ///
  /// Counts the user can act on, and no others: how many were corrected, and
  /// how many were skipped because they had already been corrected by hand. The
  /// rest of [AmountRepairResult] describes messages that were always fine or
  /// were never imported, which is not news.
  String _repairSummary(AmountRepairResult result) {
    if (result.repaired == 0) {
      return result.messagesRead == 0
          ? 'No bank messages found to check.'
          : 'Checked ${result.messagesRead} messages — nothing to fix.';
    }

    final fixed = result.repaired == 1
        ? '1 amount corrected'
        : '${result.repaired} amounts corrected';
    final kept = result.editedByHand == 0
        ? ''
        : ', ${result.editedByHand} left as you edited them';
    return '$fixed$kept.';
  }

  /// Debug-only: replaces the database contents with the demo dataset.
  ///
  /// Seeding wipes the tables directly, which bypasses the repositories'
  /// change streams, so the affected providers are invalidated afterwards to
  /// force the screens to re-read.
  Future<void> _loadDemoData(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Load demo data?'),
        content: const Text(
          'This erases all existing data and replaces it with a sample month '
          'of accounts, envelopes, and transactions.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Load'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;
    // See the note in the erase handler: the confirm dialog is an await.
    if (!context.mounted) return;

    final messenger = ScaffoldMessenger.of(context);

    try {
      final summary = await ref.read(demoDataSeederProvider).seed();

      // Was a hand-copied list that had drifted from _refreshEverything,
      // missing periodSummaryProvider - so the Insights period figures kept
      // showing the pre-demo month until something else invalidated them.
      // Seeding replaces every table, so the two call sites want the same
      // list by definition and there is no reason for a second copy.
      _refreshEverything(ref);

      messenger.showSnackBar(
        SnackBar(content: Text('Demo data loaded — $summary')),
      );
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text('Could not load demo data: $error')),
      );
    }
  }
}

/// The name prompt behind the Settings "Your Name" row.
///
/// A widget rather than an inline `AlertDialog` so the controller's lifetime is
/// tied to the dialog's: `showDialog` returns the moment `pop` is called, while
/// the route is still building through its exit transition, so disposing the
/// controller at the await site throws "used after being disposed".
class _DisplayNameDialog extends StatefulWidget {
  /// The stored name, or null when none is set.
  final String? initialName;

  const _DisplayNameDialog({required this.initialName});

  @override
  State<_DisplayNameDialog> createState() => _DisplayNameDialogState();
}

class _DisplayNameDialogState extends State<_DisplayNameDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initialName ?? '');

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Pops the text, empty string included — the caller reads that as "clear".
  void _submit() => Navigator.of(context).pop(_controller.text);

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Your name'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textCapitalization: TextCapitalization.words,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _submit(),
        decoration: const InputDecoration(
          labelText: 'Name',
          helperText: 'Leave empty to be greeted without a name.',
          border: OutlineInputBorder(),
        ),
      ),
      actions: [
        TextButton(
          // Pops null, which the caller distinguishes from an empty string.
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _submit,
          child: const Text('Save'),
        ),
      ],
    );
  }
}

class _SettingsSection extends StatelessWidget {
  final String title;
  final List<Widget> children;

  const _SettingsSection({
    required this.title,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            Spacing.screenPadding,
            Spacing.xl,
            Spacing.screenPadding,
            Spacing.sm,
          ),
          child: Text(
            title,
            style: theme.textTheme.titleSmall?.copyWith(
              color: theme.colorScheme.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        ...children,
      ],
    );
  }
}

class _SettingsTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final Widget? trailing;
  final Color? textColor;
  final VoidCallback? onTap;

  const _SettingsTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.trailing,
    this.textColor,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = textColor ?? theme.colorScheme.onSurface;

    return ListTile(
      leading: Icon(icon, color: color),
      title: Text(
        title,
        style: theme.textTheme.bodyLarge?.copyWith(color: color),
      ),
      subtitle: Text(
        subtitle,
        style: theme.textTheme.bodySmall?.copyWith(
          color: color.withOpacity(0.7),
        ),
      ),
      trailing: trailing ?? (onTap != null ? const Icon(Icons.chevron_right) : null),
      onTap: onTap,
    );
  }
}

/// The cycle day as a person would say it.
String _cycleDayLabel(int day) {
  final suffix = switch (day % 100) {
    11 || 12 || 13 => 'th',
    _ => switch (day % 10) {
        1 => 'st',
        2 => 'nd',
        3 => 'rd',
        _ => 'th',
      },
  };
  return day == 1
      ? 'The 1st of each month'
      : 'The $day$suffix of each month';
}

/// Lets the user pick the day their budget month begins.
///
/// Offered up to the 28th only. The period arithmetic clamps a 29th, 30th or
/// 31st per month, but offering one would promise a boundary the calendar cannot
/// keep in February - better to not offer it than to explain it.
Future<void> _pickCycleDay(BuildContext context, WidgetRef ref, int current) async {
  final chosen = await showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    builder: (context) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Padding(
            padding: EdgeInsets.all(Spacing.md),
            child: Text(
              'The day your money arrives is the day your budget should start.',
              textAlign: TextAlign.center,
            ),
          ),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: 28,
              itemBuilder: (context, index) {
                final day = index + 1;
                return RadioListTile<int>(
                  value: day,
                  groupValue: current,
                  title: Text(_cycleDayLabel(day)),
                  onChanged: (value) => Navigator.of(context).pop(value),
                );
              },
            ),
          ),
        ],
      ),
    ),
  );

  if (chosen == null || chosen == current) return;
  await ref.read(preferencesActionsProvider).setFirstDayOfBudgetMonth(chosen);
}

/// Nominates the savings envelope that receives leftover money each cycle.
///
/// Only savings envelopes are offered: a spending envelope would be reset by the
/// next cycle, so money swept into one would vanish. Shows why it is unavailable
/// when the user has no savings envelope yet, rather than an empty picker.
class _SweepTargetTile extends ConsumerWidget {
  final UserPreferences? preferences;

  const _SweepTargetTile({required this.preferences});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final envelopes = ref.watch(currentEnvelopesProvider).valueOrNull;
    final savings = envelopes?.where((e) => e.isSavings && !e.isArchived).toList();
    final targetId = preferences?.sweepTargetEnvelopeId;
    final target = savings?.where((e) => e.id.value == targetId).firstOrNull;

    final subtitle = switch ((savings, target)) {
      (null, _) => 'Loading...',
      ([], _) => 'Create a savings envelope to use this',
      (_, null) => 'Not set - spare money stays where it is',
      (_, final chosen?) => 'Spare money goes to ${chosen.name}',
    };

    return _SettingsTile(
      icon: Icons.savings_outlined,
      // "Spare money" rather than "leftovers", because the sweep stopped being
      // about leftovers alone. It banks two things: what a spending envelope
      // did not use, and what never went into an envelope at all - and for
      // anyone who budgets less than they earn, the second is the larger half.
      // The old wording described only the first, which is a poor thing for a
      // tile to say about a transfer the user does not confirm.
      title: 'Sweep spare money into',
      subtitle: subtitle,
      onTap: savings == null || savings.isEmpty
          ? null
          : () async {
              final chosen = await showModalBottomSheet<String?>(
                context: context,
                builder: (context) => SafeArea(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Padding(
                        padding: EdgeInsets.all(Spacing.md),
                        child: Text(
                          'At the end of each cycle, whatever is left in your '
                          'spending envelopes moves here - and so does any '
                          'money you never put in an envelope.',
                          textAlign: TextAlign.center,
                        ),
                      ),
                      for (final envelope in savings)
                        RadioListTile<String?>(
                          value: envelope.id.value,
                          groupValue: targetId,
                          title: Text(envelope.name),
                          onChanged: (value) => Navigator.of(context).pop(value),
                        ),
                      ListTile(
                        leading: const Icon(Icons.block_outlined),
                        title: const Text('Do not sweep'),
                        onTap: () => Navigator.of(context).pop(null),
                      ),
                    ],
                  ),
                ),
              );

              if (!context.mounted) return;
              await ref
                  .read(preferencesActionsProvider)
                  .setSweepTargetEnvelope(chosen);
            },
    );
  }
}
