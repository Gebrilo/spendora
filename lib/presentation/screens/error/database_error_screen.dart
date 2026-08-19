import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/theme/spacing.dart';
import '../../../data/datasources/database_provider.dart';

/// The whole app, when the database cannot be opened.
///
/// Deliberately *not* wrapped in the usual `ProviderScope`/router: the failure
/// this reports is that the database is unusable, so anything that reads it
/// would fail again. This is a plain [MaterialApp] with no provider
/// dependencies at all.
class DatabaseErrorApp extends StatelessWidget {
  const DatabaseErrorApp({this.onReset, super.key});

  /// Injected so widget tests can assert the reset was requested without
  /// destroying a real database. Defaults to the real thing.
  final Future<void> Function()? onReset;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Spendora',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      home: DatabaseErrorScreen(
        onReset: onReset ?? DatabaseProvider.instance.destroyDatabase,
      ),
    );
  }
}

/// Explains, without jargon, that the stored data cannot be decrypted, and
/// offers the one recovery that exists.
class DatabaseErrorScreen extends StatefulWidget {
  const DatabaseErrorScreen({required this.onReset, super.key});

  /// Wipes the database and its encryption key. Called only after the user
  /// confirms a dialog that says the data is permanently lost.
  final Future<void> Function() onReset;

  @override
  State<DatabaseErrorScreen> createState() => _DatabaseErrorScreenState();
}

class _DatabaseErrorScreenState extends State<DatabaseErrorScreen> {
  bool _resetting = false;
  bool _resetDone = false;
  bool _resetFailed = false;

  Future<void> _confirmAndReset() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Reset app data?'),
        content: const Text(
          'Every account, envelope, and transaction on this device will be '
          'deleted. This cannot be undone and the data is permanently lost.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Reset'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    setState(() {
      _resetting = true;
      _resetFailed = false;
    });

    try {
      await widget.onReset();
      if (!mounted) return;
      setState(() {
        _resetting = false;
        _resetDone = true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _resetting = false;
        _resetFailed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(Spacing.screenPadding),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(
                  Icons.lock_outline,
                  size: 64,
                  color: theme.colorScheme.error,
                ),
                const SizedBox(height: Spacing.xxl),
                Text(
                  _resetDone
                      ? 'Spendora has been reset'
                      : "Spendora can't open your data",
                  textAlign: TextAlign.center,
                  style: theme.textTheme.headlineSmall,
                ),
                const SizedBox(height: Spacing.lg),
                Text(
                  _resetDone
                      ? 'Please close Spendora and open it again to start '
                          'fresh.'
                      : 'Your budget is stored locked on this device, and the '
                          'key that unlocks it is no longer available. That '
                          'can happen after restoring a backup onto a new '
                          'device, or if the phone cleared the app\u2019s '
                          'secure storage.\n\n'
                          'Spendora will not open your budget with a new key, '
                          'because that would quietly leave everything you '
                          'have recorded unreadable while showing you an '
                          'empty budget.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                if (!_resetDone) ...[
                  const SizedBox(height: Spacing.xxl),
                  Text(
                    'The only way forward is to start over. Your existing '
                    'accounts, envelopes, and transactions cannot be '
                    'recovered.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: Spacing.section),
                  FilledButton(
                    onPressed: _resetting ? null : _confirmAndReset,
                    style: FilledButton.styleFrom(
                      backgroundColor: theme.colorScheme.error,
                      foregroundColor: theme.colorScheme.onError,
                    ),
                    child: Text(
                      _resetting ? 'Resetting\u2026' : 'Reset app data',
                    ),
                  ),
                ],
                if (_resetFailed) ...[
                  const SizedBox(height: Spacing.lg),
                  Text(
                    'The reset did not finish. Please try again.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
