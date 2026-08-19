import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../application/providers/providers.dart';
import '../../../core/theme/spacing.dart';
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
  void _refreshEverything(WidgetRef ref) {
    ref.invalidate(currentBudgetPeriodProvider);
    ref.invalidate(currentEnvelopesProvider);
    ref.invalidate(recentTransactionsProvider);
    ref.invalidate(needsReviewCountProvider);
    ref.invalidate(needsReviewTransactionsProvider);
    ref.invalidate(accountsProvider);
    ref.invalidate(activeAccountsProvider);
    ref.invalidate(currentMonthSummaryProvider);
    ref.invalidate(periodSummaryProvider);
    ref.invalidate(topMerchantsProvider);
    ref.invalidate(monthlyTrendProvider);
    ref.invalidate(userPreferencesProvider);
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

    final messenger = ScaffoldMessenger.of(context);

    try {
      final summary = await ref.read(demoDataSeederProvider).seed();

      ref.invalidate(currentBudgetPeriodProvider);
      ref.invalidate(currentEnvelopesProvider);
      ref.invalidate(recentTransactionsProvider);
      ref.invalidate(needsReviewCountProvider);
      ref.invalidate(needsReviewTransactionsProvider);
      ref.invalidate(accountsProvider);
      ref.invalidate(activeAccountsProvider);
      ref.invalidate(currentMonthSummaryProvider);
      ref.invalidate(topMerchantsProvider);
      ref.invalidate(monthlyTrendProvider);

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
