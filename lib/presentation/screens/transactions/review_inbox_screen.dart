import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../application/providers/providers.dart';
import '../../../core/theme/spacing.dart';
import '../../../domain/entities/envelope.dart';
import '../../../domain/entities/transaction.dart';
import '../../widgets/envelope_icons.dart';
import '../../widgets/money_text.dart';

/// Lets the user categorize or dismiss imported transactions that the parser
/// could not confidently assign to an envelope.
class ReviewInboxScreen extends ConsumerWidget {
  const ReviewInboxScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pendingAsync = ref.watch(needsReviewTransactionsProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Needs Review')),
      body: pendingAsync.when(
        data: (pending) {
          if (pending.isEmpty) return const _AllReviewedState();

          return ListView.separated(
            padding: const EdgeInsets.all(Spacing.screenPadding),
            itemCount: pending.length,
            separatorBuilder: (_, __) => const SizedBox(height: Spacing.md),
            itemBuilder: (context, index) => _ReviewCard(
              transaction: pending[index],
            ),
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(Spacing.screenPadding),
            child: Text('Could not load transactions: $error'),
          ),
        ),
      ),
    );
  }
}

class _ReviewCard extends ConsumerStatefulWidget {
  final Transaction transaction;

  const _ReviewCard({required this.transaction});

  @override
  ConsumerState<_ReviewCard> createState() => _ReviewCardState();
}

class _ReviewCardState extends ConsumerState<_ReviewCard> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final transaction = widget.transaction;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(Spacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        transaction.displayMerchant,
                        style: theme.textTheme.titleMedium,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${transaction.transactionType.displayName} · '
                        '${_formatDate(transaction.transactionDate)}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                MoneyText(
                  money: transaction.signedAmount,
                  style: theme.textTheme.titleMedium,
                  showSign: true,
                ),
              ],
            ),
            const SizedBox(height: Spacing.md),

            if (_busy)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: Spacing.sm),
                child: LinearProgressIndicator(),
              )
            else
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _pickEnvelope,
                      icon: const Icon(Icons.folder_outlined, size: 18),
                      label: const Text('Categorize'),
                    ),
                  ),
                  const SizedBox(width: Spacing.sm),
                  IconButton(
                    onPressed: _ignore,
                    icon: const Icon(Icons.block),
                    tooltip: 'Ignore',
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  static String _formatDate(DateTime date) {
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    return '${date.day} ${months[date.month - 1]}';
  }

  Future<void> _pickEnvelope() async {
    final envelopes = await ref.read(currentEnvelopesProvider.future);
    if (!mounted) return;

    if (envelopes.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Create an envelope first')),
      );
      return;
    }

    final chosen = await showModalBottomSheet<Envelope>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.all(Spacing.md),
              child: Text(
                'Move to envelope',
                style: Theme.of(sheetContext).textTheme.titleMedium,
              ),
            ),
            ...envelopes.map(
              (envelope) => ListTile(
                leading: Icon(envelopeIconData(envelope.icon)),
                title: Text(envelope.name),
                subtitle: Text(
                  'Remaining ${envelope.availableAmount.format()}',
                ),
                onTap: () => Navigator.of(sheetContext).pop(envelope),
              ),
            ),
          ],
        ),
      ),
    );

    if (chosen == null || !mounted) return;

    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);

    try {
      await ref
          .read(transactionActionsProvider)
          .categorize(widget.transaction, chosen.id);

      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'Moved to ${chosen.name}. Future imports will match automatically.',
          ),
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _busy = false);
      messenger.showSnackBar(
        SnackBar(content: Text('Could not categorize: $error')),
      );
    }
  }

  Future<void> _ignore() async {
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);

    try {
      await ref.read(transactionActionsProvider).ignore(widget.transaction.id);
    } catch (error) {
      if (mounted) setState(() => _busy = false);
      messenger.showSnackBar(
        SnackBar(content: Text('Could not ignore transaction: $error')),
      );
    }
  }
}

class _AllReviewedState extends StatelessWidget {
  const _AllReviewedState();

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
              Icons.check_circle_outline,
              size: 64,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: Spacing.lg),
            Text(
              'Nothing to review',
              style: theme.textTheme.titleMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: Spacing.sm),
            Text(
              'Imported transactions that need a category will appear here',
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
