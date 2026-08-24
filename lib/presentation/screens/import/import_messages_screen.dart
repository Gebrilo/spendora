import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../application/providers/message_ingestion_providers.dart';
import '../../../application/providers/preferences_providers.dart';
import '../../../application/services/message_ingestion/message_ingestion.dart';
import '../../../core/theme/spacing.dart';
import '../../../domain/entities/user_preferences.dart';
import '../../navigation/app_router.dart';

/// Screen for importing bank messages.
///
/// Provides multiple ways to import:
/// - Scan SMS inbox (Android only, requires permission)
/// - Paste message text
/// - Preview parsing result
class ImportMessagesScreen extends ConsumerStatefulWidget {
  const ImportMessagesScreen({super.key});

  @override
  ConsumerState<ImportMessagesScreen> createState() =>
      _ImportMessagesScreenState();
}

class _ImportMessagesScreenState extends ConsumerState<ImportMessagesScreen> {
  final _pasteController = TextEditingController();
  bool _showPasteField = false;

  @override
  void dispose() {
    _pasteController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final smsPermission = ref.watch(smsPermissionStatusProvider);
    final scanState = ref.watch(smsScanNotifierProvider);
    final importState = ref.watch(messageImportNotifierProvider);
    final preferences = ref.watch(userPreferencesProvider).valueOrNull;

    // Read back through SmsScanConfig rather than off the entity, so every
    // number on this screen is the number the scan will actually use. The
    // entity is deliberately unclamped, so a window restored from a backup or
    // written by an older build can sit outside the supported range; promising
    // the user a 5,000-day scan that the config will cut to 730 would be worse
    // than showing 730. The message cap comes from the same place for the same
    // reason - one formula owns it, and it is not restated here.
    final scanConfig =
        preferences == null ? null : SmsScanConfig.fromPreferences(preferences);
    // Covers the loading frame only. Taken from the config's own default
    // rather than typed again, so the last hardcoded 90 on this path is gone
    // and this cannot drift from `SmsScanConfig`. It is still a guess: for the
    // one frame before preferences arrive, someone who stored 365 is told the
    // card reads "the last 90 days" while the tile above it says "Loading...".
    // Left as a guess rather than hidden, because blanking the card's whole
    // description for a frame flickers worse than a number that is briefly the
    // default.
    final lookbackDays = scanConfig?.lookbackPeriod.inDays ??
        const SmsScanConfig().lookbackPeriod.inDays;

    // Provider-backed rather than `Platform.isAndroid` directly: the host
    // running the widget tests is neither Android nor iOS, so a bare dart:io
    // check makes both platform sections untestable. `messages_step.dart`
    // already reads `isIosProvider` this way.
    final isAndroid = ref.watch(isAndroidProvider);
    final isIos = ref.watch(isIosProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Import Messages'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(Spacing.screenPadding),
        children: [
          // SMS Import Section (Android only)
          if (isAndroid) ...[
            _SectionHeader(
              title: 'Scan SMS Inbox',
              subtitle: 'Automatically import from bank messages',
            ),
            const SizedBox(height: Spacing.sm),
            // Outside the card, not inside its idle branch. Inside, the row
            // vanished the moment a scan completed - which is precisely when
            // someone decides they want more history and comes looking for it.
            _ScanWindowTile(
              config: scanConfig,
              storedDays: preferences?.scanLookbackDays,
            ),
            const SizedBox(height: Spacing.sm),
            _SmsImportCard(
              lookbackDays: lookbackDays,
              permissionStatus: smsPermission,
              scanState: scanState,
              onRequestPermission: () async {
                final service = ref.read(smsPermissionServiceProvider);
                final status = await service.requestPermission();
                // Refresh the permission status
                ref.invalidate(smsPermissionStatusProvider);
              },
              onOpenSettings: () async {
                final service = ref.read(smsPermissionServiceProvider);
                await service.openAppSettings();
              },
              onStartScan: () {
                ref.read(smsScanNotifierProvider.notifier).startScan();
              },
            ),
            const SizedBox(height: Spacing.xl),
          ],

          // Paste Message Section
          _SectionHeader(
            title: 'Paste Message',
            subtitle: 'Manually paste a bank SMS',
          ),
          const SizedBox(height: Spacing.md),
          _PasteImportCard(
            controller: _pasteController,
            showField: _showPasteField,
            importState: importState,
            onToggleField: () {
              setState(() {
                _showPasteField = !_showPasteField;
                if (!_showPasteField) {
                  _pasteController.clear();
                  ref.read(messageImportNotifierProvider.notifier).reset();
                }
              });
            },
            onPasteFromClipboard: () async {
              final data = await Clipboard.getData('text/plain');
              if (data?.text != null) {
                _pasteController.text = data!.text!;
              }
            },
            onImport: () {
              final text = _pasteController.text.trim();
              if (text.isNotEmpty) {
                ref.read(messageImportNotifierProvider.notifier).importText(text);
              }
            },
            onClear: () {
              _pasteController.clear();
              ref.read(messageImportNotifierProvider.notifier).reset();
            },
          ),

          const SizedBox(height: Spacing.xl),

          // iOS Setup Section (iOS only)
          if (isIos) ...[
            _SectionHeader(
              title: 'iOS Import Setup',
              subtitle: 'Configure Shortcuts automation',
            ),
            const SizedBox(height: Spacing.md),
            _IosSetupCard(
              onOpenSetup: () => context.push(AppRoutes.iosSetup),
            ),
            const SizedBox(height: Spacing.xl),
          ],

          // Share Intent Info
          _SectionHeader(
            title: 'Share from SMS App',
            subtitle: 'Alternative import method',
          ),
          const SizedBox(height: Spacing.md),
          _ShareInfoCard(),

          const SizedBox(height: Spacing.xl),

          // Diagnostic Info
          _DiagnosticSection(),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;
  final String subtitle;

  const _SectionHeader({
    required this.title,
    required this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          subtitle,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _SmsImportCard extends StatelessWidget {
  final int lookbackDays;
  final AsyncValue<SmsPermissionStatus> permissionStatus;
  final SmsScanState scanState;
  final VoidCallback onRequestPermission;
  final VoidCallback onOpenSettings;
  final VoidCallback onStartScan;

  const _SmsImportCard({
    required this.lookbackDays,
    required this.permissionStatus,
    required this.scanState,
    required this.onRequestPermission,
    required this.onOpenSettings,
    required this.onStartScan,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(Spacing.md),
        child: permissionStatus.when(
          loading: () => const Center(
            child: CircularProgressIndicator(),
          ),
          error: (e, _) => _ErrorContent(
            message: 'Could not check SMS permission',
            onRetry: onRequestPermission,
          ),
          data: (status) => _buildContent(context, status),
        ),
      ),
    );
  }

  Widget _buildContent(BuildContext context, SmsPermissionStatus status) {
    final theme = Theme.of(context);

    switch (status) {
      case SmsPermissionStatus.granted:
        return _buildScanContent(context);

      case SmsPermissionStatus.denied:
        return _PermissionRequestContent(
          icon: Icons.sms_outlined,
          title: 'SMS Permission Required',
          description: SmsPermissionRationale.shortDescription,
          buttonText: 'Grant Permission',
          onPressed: onRequestPermission,
        );

      case SmsPermissionStatus.permanentlyDenied:
        return _PermissionRequestContent(
          icon: Icons.settings,
          title: 'Permission Denied',
          description:
              'SMS permission was denied. Please enable it in app settings to use automatic import.',
          buttonText: 'Open Settings',
          onPressed: onOpenSettings,
        );

      case SmsPermissionStatus.notSupported:
        return _PermissionRequestContent(
          icon: Icons.info_outline,
          title: 'Not Available',
          description:
              'SMS reading is not available on this platform. Use the paste or share methods instead.',
          buttonText: null,
          onPressed: null,
        );

      case SmsPermissionStatus.unknown:
        return _PermissionRequestContent(
          icon: Icons.help_outline,
          title: 'Unknown Status',
          description: 'Could not determine SMS permission status.',
          buttonText: 'Check Permission',
          onPressed: onRequestPermission,
        );
    }
  }

  Widget _buildScanContent(BuildContext context) {
    final theme = Theme.of(context);

    return switch (scanState) {
      SmsScanIdle() => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.check_circle,
                  color: theme.colorScheme.primary,
                  size: 20,
                ),
                const SizedBox(width: Spacing.sm),
                Text(
                  'SMS Permission Granted',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.primary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: Spacing.md),
            Text(
              'Scan your SMS inbox to find and import CIB bank messages from '
              'the last $lookbackDays days.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: Spacing.md),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: onStartScan,
                icon: const Icon(Icons.search),
                label: const Text('Start Scan'),
              ),
            ),
          ],
        ),
      SmsScanScanning(processed: var processed, total: var total) => Column(
          children: [
            const SizedBox(height: Spacing.md),
            LinearProgressIndicator(
              value: total > 0 ? processed / total : null,
            ),
            const SizedBox(height: Spacing.md),
            Text(
              'Scanning messages... $processed${total > 0 ? ' / $total' : ''}',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: Spacing.md),
          ],
        ),
      SmsScanCompleted(result: var result) => _ScanResultContent(result: result),
      SmsScanError(message: var message) => _ErrorContent(
          message: message,
          onRetry: onStartScan,
        ),
    };
  }
}

/// The scan window, and what a wide one costs.
///
/// The cost is stated as a line of helper text rather than a warning: it is
/// real but small at the default, and only becomes interesting near the top of
/// the range. A dialog would make every choice feel dangerous, and a permanent
/// warning colour would make the default look like a mistake.
///
/// The figures move with the setting, which is the one thing fixed prose
/// cannot do - it puts the cost under the user's finger while they are
/// deciding. That is true of one of the two figures, and only one.
///
/// The cap is derived: it is [SmsScanConfig.maxMessages], the same number the
/// scan hands to `SmsInboxReader` as a SQL LIMIT, so it cannot drift from the
/// behaviour it describes. Note it is pinned at its floor of 500 for windows
/// under about two months, so it genuinely stops tracking down there rather
/// than the text merely rounding.
///
/// The interval is not derived. It is the word "hourly" typed into the helper
/// text below, and `scanFrequency` is neither imported nor read here. That is
/// deliberate: `scanFrequency` is a `Duration`, and turning
/// `Duration(hours: 1)` into the adverb "hourly" - and into "every hour" a
/// clause later - needs a formatter that would exist for these two words and
/// nothing else. So the interval is prose, and it carries what prose carries:
/// changing `scanFrequency` in `scan_task.dart` will not fail a test here, and
/// obliges whoever changes it to rewrite both mentions below by hand. That is
/// the same hand-maintenance [UserPreferences.scanLookbackDays] already
/// records for the prose mentions of the window inside `scan_task.dart`.
class _ScanWindowTile extends ConsumerWidget {
  final SmsScanConfig? config;

  /// The window as stored, before [SmsScanConfig.fromPreferences] clamps it.
  ///
  /// Kept apart from [config] so the picker can tell "the user re-picked the
  /// number already stored" from "the user picked the number we have been
  /// *showing* them, which is not what is stored". Only the second is a repair
  /// of an out-of-range row, and only comparing against this value performs
  /// it. Null while preferences are still loading, when the tile is disabled
  /// anyway.
  final int? storedDays;

  const _ScanWindowTile({required this.config, required this.storedDays});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final current = config;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.history),
          title: const Text('Scan the last'),
          subtitle: Text(
            current == null
                ? 'Loading...'
                : '${current.lookbackPeriod.inDays} days',
          ),
          trailing: const Icon(Icons.chevron_right),
          // Disabled until preferences load, so a tap can never open the
          // picker on a value the screen has not read yet.
          onTap: current == null
              ? null
              : () => _pickLookback(
                    context,
                    ref,
                    displayDays: current.lookbackPeriod.inDays,
                    storedDays: storedDays ?? current.lookbackPeriod.inDays,
                  ),
        ),
        if (current != null)
          Padding(
            // Lines the cost up with the tile's title and subtitle rather than
            // with the icon: the tile above has `contentPadding: zero` and a
            // 24px leading icon, and ListTile's default `horizontalTitleGap`
            // is 16, so its text column starts at 24 + 16. Without this the
            // sentence starts under the icon and reads as a separate block.
            // Both figures are ListTile defaults this screen does not
            // override; a theme that overrode either would need this to
            // follow.
            padding: const EdgeInsets.only(left: _tileTextInset),
            child: Text(
              // "hourly" and "every hour" are `scanFrequency` written out by
              // hand - see this class's doc comment. Nothing here reads it,
              // and nothing here will fail if it changes.
              'Re-read in full by the hourly background scan, up to '
              '${current.maxMessages} messages each time. A longer window '
              'costs battery every hour, not just once.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }
}

/// Windows offered as one tap each. Custom covers everything between.
const List<int> _lookbackPresets = <int>[30, 60, 90, 180, 365];

/// Left inset that lines a bare child up with a zero-padded ListTile's title.
///
/// A 24px leading icon plus ListTile's default 16px `horizontalTitleGap`.
const double _tileTextInset = 40;

/// Lets the user choose how far back a scan reads.
///
/// [displayDays] is the clamped window the tile is showing, so the dialog
/// opens on the number the user is looking at. [storedDays] is the raw row,
/// and it is the only thing the "did anything change" check may compare
/// against: with 5,000 stored the tile shows 730, and against the *displayed*
/// value a user who deliberately picks 730 changes nothing and the 5,000 stays
/// in SQLite forever. Against the stored value that same tap writes 730 and
/// repairs the row. The two differ only when the stored window is out of
/// range, which is the only case where the repair is needed.
Future<void> _pickLookback(
  BuildContext context,
  WidgetRef ref, {
  required int displayDays,
  required int storedDays,
}) async {
  final chosen = await showDialog<int>(
    context: context,
    builder: (_) => _ScanWindowDialog(initialDays: displayDays),
  );

  if (chosen == null || chosen == storedDays) return;

  await ref.read(preferencesActionsProvider).setScanLookbackDays(chosen);

  // The setter is what clamps; this only reports it. A typed 5,000 is stored
  // as 730, and the row quietly settling on a different number than the one
  // just typed reads as the field having been ignored.
  final clamped = chosen.clamp(
    UserPreferences.minScanLookbackDays,
    UserPreferences.maxScanLookbackDays,
  );
  if (clamped != chosen && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '$chosen is outside the supported '
          '${UserPreferences.minScanLookbackDays}-'
          '${UserPreferences.maxScanLookbackDays} days. '
          'The scan window is now $clamped.',
        ),
      ),
    );
  }
}

class _ScanWindowDialog extends StatefulWidget {
  final int initialDays;

  const _ScanWindowDialog({required this.initialDays});

  @override
  State<_ScanWindowDialog> createState() => _ScanWindowDialogState();
}

class _ScanWindowDialogState extends State<_ScanWindowDialog> {
  /// The selected preset, or null for Custom - which is why the radio group is
  /// typed nullable rather than carrying a sentinel day count.
  int? _preset;
  late final TextEditingController _customDays;

  @override
  void initState() {
    super.initState();
    final isPreset = _lookbackPresets.contains(widget.initialDays);
    _preset = isPreset ? widget.initialDays : null;
    // A window that is not one of the presets opens the field already holding
    // it, so Save without an edit is not a silent change.
    _customDays = TextEditingController(
      text: isPreset ? '' : '${widget.initialDays}',
    );
  }

  @override
  void dispose() {
    _customDays.dispose();
    super.dispose();
  }

  void _save() {
    final preset = _preset;
    if (preset != null) {
      Navigator.of(context).pop(preset);
      return;
    }
    // An empty or unparseable field is not a number to clamp, so it pops null
    // and leaves the stored window alone, exactly as Cancel would.
    Navigator.of(context).pop(int.tryParse(_customDays.text.trim()));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Scan the last'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // RadioGroup rather than per-tile groupValue/onChanged, which
            // Flutter deprecated after 3.32. Same control, current API.
            //
            // Typed nullable so Custom can be a member of the same group: it
            // is the absence of a preset rather than a sixth day count, and
            // making it null keeps that out of the parsed value. A sentinel
            // day count would have to be excluded again at every read.
            RadioGroup<int?>(
              groupValue: _preset,
              onChanged: (value) => setState(() => _preset = value),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final days in _lookbackPresets)
                    RadioListTile<int?>(
                      value: days,
                      contentPadding: EdgeInsets.zero,
                      title: Text('$days days'),
                    ),
                  const RadioListTile<int?>(
                    value: null,
                    contentPadding: EdgeInsets.zero,
                    title: Text('Custom'),
                  ),
                ],
              ),
            ),
            if (_preset == null)
              Padding(
                padding: const EdgeInsets.only(bottom: Spacing.sm),
                child: TextField(
                  controller: _customDays,
                  autofocus: true,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: InputDecoration(
                    labelText: 'Days',
                    helperText: '${UserPreferences.minScanLookbackDays} to '
                        '${UserPreferences.maxScanLookbackDays}',
                    border: const OutlineInputBorder(),
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _save,
          child: const Text('Save'),
        ),
      ],
    );
  }
}

class _ScanResultContent extends StatelessWidget {
  final SmsScanResult result;

  const _ScanResultContent({required this.result});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              Icons.check_circle,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(width: Spacing.sm),
            Text(
              'Scan Complete',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        const SizedBox(height: Spacing.md),
        _ResultRow(label: 'Messages scanned', value: '${result.totalScanned}'),
        _ResultRow(label: 'Bank messages found', value: '${result.matched}'),
        _ResultRow(label: 'New transactions', value: '${result.processed}'),
        _ResultRow(label: 'Already imported', value: '${result.duplicates}'),
        _ResultRow(label: 'Skipped (non-financial)', value: '${result.skipped}'),
        if (result.failed > 0)
          _ResultRow(
            label: 'Failed',
            value: '${result.failed}',
            isError: true,
          ),
        const SizedBox(height: Spacing.sm),
        Text(
          'Duration: ${result.duration.inSeconds}s',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _ResultRow extends StatelessWidget {
  final String label;
  final String value;
  final bool isError;

  const _ResultRow({
    required this.label,
    required this.value,
    this.isError = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: theme.textTheme.bodySmall,
          ),
          Text(
            value,
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w600,
              color: isError ? theme.colorScheme.error : null,
            ),
          ),
        ],
      ),
    );
  }
}

class _PermissionRequestContent extends StatelessWidget {
  final IconData icon;
  final String title;
  final String description;
  final String? buttonText;
  final VoidCallback? onPressed;

  const _PermissionRequestContent({
    required this.icon,
    required this.title,
    required this.description,
    required this.buttonText,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Column(
      children: [
        Icon(
          icon,
          size: 48,
          color: theme.colorScheme.primary,
        ),
        const SizedBox(height: Spacing.md),
        Text(
          title,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: Spacing.sm),
        Text(
          description,
          style: theme.textTheme.bodySmall,
          textAlign: TextAlign.center,
        ),
        if (buttonText != null && onPressed != null) ...[
          const SizedBox(height: Spacing.md),
          FilledButton(
            onPressed: onPressed,
            child: Text(buttonText!),
          ),
        ],
      ],
    );
  }
}

class _ErrorContent extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;

  const _ErrorContent({
    required this.message,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Column(
      children: [
        Icon(
          Icons.error_outline,
          size: 48,
          color: theme.colorScheme.error,
        ),
        const SizedBox(height: Spacing.md),
        Text(
          message,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.error,
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: Spacing.md),
        OutlinedButton(
          onPressed: onRetry,
          child: const Text('Retry'),
        ),
      ],
    );
  }
}

class _PasteImportCard extends StatelessWidget {
  final TextEditingController controller;
  final bool showField;
  final MessageImportState importState;
  final VoidCallback onToggleField;
  final VoidCallback onPasteFromClipboard;
  final VoidCallback onImport;
  final VoidCallback onClear;

  const _PasteImportCard({
    required this.controller,
    required this.showField,
    required this.importState,
    required this.onToggleField,
    required this.onPasteFromClipboard,
    required this.onImport,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(Spacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!showField)
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: onToggleField,
                  icon: const Icon(Icons.paste),
                  label: const Text('Paste Bank Message'),
                ),
              )
            else ...[
              TextField(
                controller: controller,
                maxLines: 5,
                decoration: InputDecoration(
                  hintText: 'Paste your bank SMS message here...',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    icon: const Icon(Icons.content_paste),
                    onPressed: onPasteFromClipboard,
                    tooltip: 'Paste from clipboard',
                  ),
                ),
              ),
              const SizedBox(height: Spacing.md),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: onClear,
                      child: const Text('Cancel'),
                    ),
                  ),
                  const SizedBox(width: Spacing.md),
                  Expanded(
                    child: FilledButton(
                      onPressed:
                          importState is MessageImportProcessing ? null : onImport,
                      child: importState is MessageImportProcessing
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Import'),
                    ),
                  ),
                ],
              ),
              if (importState is MessageImportSuccess) ...[
                const SizedBox(height: Spacing.md),
                _ImportResultBanner(
                  result: (importState as MessageImportSuccess).result,
                ),
              ],
              if (importState is MessageImportError) ...[
                const SizedBox(height: Spacing.md),
                Container(
                  padding: const EdgeInsets.all(Spacing.sm),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.errorContainer,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.error_outline,
                        color: theme.colorScheme.onErrorContainer,
                        size: 20,
                      ),
                      const SizedBox(width: Spacing.sm),
                      Expanded(
                        child: Text(
                          (importState as MessageImportError).message,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onErrorContainer,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _ImportResultBanner extends StatelessWidget {
  final IngestionResult result;

  const _ImportResultBanner({required this.result});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    final (icon, color, message) = switch (result) {
      IngestionSuccess(description: var desc, needsReview: var review) => (
          review ? Icons.rate_review : Icons.check_circle,
          review
              ? theme.colorScheme.tertiary
              : theme.colorScheme.primary,
          review ? 'Imported: $desc (needs review)' : 'Imported: $desc',
        ),
      IngestionSkipped(reason: var reason) => (
          Icons.skip_next,
          theme.colorScheme.onSurfaceVariant,
          'Skipped: $reason',
        ),
      IngestionDuplicate() => (
          Icons.content_copy,
          theme.colorScheme.onSurfaceVariant,
          'Already imported (duplicate)',
        ),
      IngestionFailed(error: var error) => (
          Icons.error_outline,
          theme.colorScheme.error,
          'Failed: $error',
        ),
    };

    return Container(
      padding: const EdgeInsets.all(Spacing.sm),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: Spacing.sm),
          Expanded(
            child: Text(
              message,
              style: theme.textTheme.bodySmall?.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}

class _IosSetupCard extends StatelessWidget {
  final VoidCallback onOpenSetup;

  const _IosSetupCard({required this.onOpenSetup});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(Spacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.auto_awesome,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: Spacing.sm),
                Expanded(
                  child: Text(
                    'Shortcuts Automation',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: Spacing.md),
            Text(
              'Set up iOS Shortcuts to automatically import bank messages when they arrive.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: Spacing.md),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: onOpenSetup,
                icon: const Icon(Icons.settings),
                label: const Text('View Setup Guide'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ShareInfoCard extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(Spacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.share,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: Spacing.sm),
                Text(
                  'Share to Import',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: Spacing.md),
            Text(
              'You can also import messages by sharing them directly from your SMS app:',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: Spacing.sm),
            _InstructionStep(number: '1', text: 'Open your SMS app'),
            _InstructionStep(number: '2', text: 'Long-press a bank message'),
            _InstructionStep(number: '3', text: 'Tap Share'),
            _InstructionStep(number: '4', text: 'Select Spendora'),
          ],
        ),
      ),
    );
  }
}

class _InstructionStep extends StatelessWidget {
  final String number;
  final String text;

  const _InstructionStep({
    required this.number,
    required this.text,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Container(
            width: 20,
            height: 20,
            decoration: BoxDecoration(
              color: theme.colorScheme.primaryContainer,
              shape: BoxShape.circle,
            ),
            alignment: Alignment.center,
            child: Text(
              number,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onPrimaryContainer,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: Spacing.sm),
          Text(
            text,
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

class _DiagnosticSection extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final smsReader = ref.watch(smsInboxReaderProvider);

    return Card(
      color: theme.colorScheme.surfaceContainerHighest.withOpacity(0.5),
      child: Padding(
        padding: const EdgeInsets.all(Spacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Diagnostic Info',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: Spacing.sm),
            _DiagnosticRow(
              label: 'Platform',
              value: Platform.operatingSystem,
            ),
            _DiagnosticRow(
              label: 'SMS Available',
              value: smsReader.isAvailable ? 'Yes' : 'No',
            ),
            FutureBuilder<bool>(
              future: smsReader.isEnabled,
              builder: (context, snapshot) {
                return _DiagnosticRow(
                  label: 'SMS Enabled',
                  value: snapshot.data == true ? 'Yes' : 'No',
                );
              },
            ),
            _DiagnosticRow(
              label: 'Source ID',
              value: smsReader.sourceId,
            ),
          ],
        ),
      ),
    );
  }
}

class _DiagnosticRow extends StatelessWidget {
  final String label;
  final String value;

  const _DiagnosticRow({
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          Text(
            value,
            style: theme.textTheme.bodySmall?.copyWith(
              fontFamily: 'monospace',
            ),
          ),
        ],
      ),
    );
  }
}
