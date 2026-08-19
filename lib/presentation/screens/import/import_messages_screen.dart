import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../application/providers/message_ingestion_providers.dart';
import '../../../application/services/message_ingestion/message_ingestion.dart';
import '../../../core/theme/spacing.dart';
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
    final theme = Theme.of(context);
    final smsPermission = ref.watch(smsPermissionStatusProvider);
    final scanState = ref.watch(smsScanNotifierProvider);
    final importState = ref.watch(messageImportNotifierProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Import Messages'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(Spacing.screenPadding),
        children: [
          // SMS Import Section (Android only)
          if (Platform.isAndroid) ...[
            _SectionHeader(
              title: 'Scan SMS Inbox',
              subtitle: 'Automatically import from bank messages',
            ),
            const SizedBox(height: Spacing.md),
            _SmsImportCard(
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
          if (Platform.isIOS) ...[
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
  final AsyncValue<SmsPermissionStatus> permissionStatus;
  final SmsScanState scanState;
  final VoidCallback onRequestPermission;
  final VoidCallback onOpenSettings;
  final VoidCallback onStartScan;

  const _SmsImportCard({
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
              'Scan your SMS inbox to find and import CIB bank messages from the last 90 days.',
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
