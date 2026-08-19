import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../application/providers/providers.dart';
import '../../../core/theme/spacing.dart';
import '../../../domain/entities/envelope.dart';
import '../../../domain/entities/merchant_rule.dart';
import '../../widgets/envelope_icons.dart';

/// The categorization rules the app has learned or the user has set.
final _rulesProvider = FutureProvider<List<MerchantRule>>((ref) async {
  return ref.watch(merchantRuleRepositoryProvider).getActive();
});

/// Lists merchant rules and lets the user remove ones that guess wrong.
class RulesScreen extends ConsumerWidget {
  const RulesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rulesAsync = ref.watch(_rulesProvider);
    final envelopesAsync = ref.watch(currentEnvelopesProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Categorization Rules')),
      body: rulesAsync.when(
        data: (rules) {
          if (rules.isEmpty) return const _EmptyState();

          final envelopesById = <String, Envelope>{
            for (final envelope in envelopesAsync.valueOrNull ?? const [])
              envelope.id.value: envelope,
          };

          return ListView.separated(
            padding: const EdgeInsets.symmetric(vertical: Spacing.sm),
            itemCount: rules.length,
            separatorBuilder: (_, __) => const Divider(height: 1),
            itemBuilder: (context, index) {
              final rule = rules[index];
              final envelope = envelopesById[rule.envelopeId.value];

              return ListTile(
                leading: Icon(
                  envelope == null
                      ? Icons.help_outline
                      : envelopeIconData(envelope.icon),
                ),
                title: Text(rule.merchantPattern),
                subtitle: Text(
                  [
                    envelope?.name ?? 'Unknown envelope',
                    rule.source.displayName,
                    'used ${rule.usageCount}×',
                  ].join(' · '),
                ),
                trailing: IconButton(
                  icon: const Icon(Icons.delete_outline),
                  tooltip: 'Delete rule',
                  onPressed: () => _delete(context, ref, rule),
                ),
              );
            },
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(Spacing.screenPadding),
            child: Text('Could not load rules: $error'),
          ),
        ),
      ),
    );
  }

  Future<void> _delete(
    BuildContext context,
    WidgetRef ref,
    MerchantRule rule,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete rule?'),
        content: Text(
          'Transactions matching "${rule.merchantPattern}" will no longer be '
          'categorized automatically.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    await ref.read(merchantRuleRepositoryProvider).delete(rule.id);
    ref.invalidate(_rulesProvider);
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(Spacing.xxl),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.rule,
              size: 64,
              color: theme.colorScheme.outline,
            ),
            const SizedBox(height: Spacing.lg),
            Text(
              'No rules yet',
              style: theme.textTheme.titleMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: Spacing.sm),
            Text(
              'Categorizing a transaction in the review inbox teaches the app '
              'to recognise that merchant next time',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.outline,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
