import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../application/providers/providers.dart';
import '../../../core/theme/spacing.dart';
import '../../widgets/envelope_card.dart';
import '../../navigation/app_router.dart';

/// Envelopes management screen.
class EnvelopesScreen extends ConsumerWidget {
  const EnvelopesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final envelopesAsync = ref.watch(currentEnvelopesProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Envelopes'),
        actions: [
          IconButton(
            icon: const Icon(Icons.add),
            onPressed: () => context.push(AppRoutes.envelopeCreate),
          ),
        ],
      ),
      body: envelopesAsync.when(
        data: (envelopes) {
          if (envelopes.isEmpty) {
            return const _EmptyEnvelopesState();
          }

          return ReorderableListView.builder(
            padding: const EdgeInsets.only(
              top: Spacing.md,
              bottom: 100,
            ),
            itemCount: envelopes.length,
            onReorder: (oldIndex, newIndex) {
              // ReorderableListView reports the target index before the
              // dragged item is removed, so shift it down when moving down.
              final to = newIndex > oldIndex ? newIndex - 1 : newIndex;
              final ordered = [...envelopes];
              ordered.insert(to, ordered.removeAt(oldIndex));
              ref
                  .read(envelopeActionsProvider)
                  .reorder(ordered.map((e) => e.id).toList());
            },
            itemBuilder: (context, index) {
              final envelope = envelopes[index];
              return Padding(
                key: ValueKey(envelope.id),
                padding: const EdgeInsets.symmetric(
                  horizontal: Spacing.screenPadding,
                  vertical: Spacing.xs,
                ),
                child: EnvelopeCard(
                  envelope: envelope,
                  colorIndex: index,
                  showDetails: true,
                  onTap: () => context.push('/envelopes/${envelope.id.value}'),
                ),
              );
            },
          );
        },
        loading: () => const Center(
          child: CircularProgressIndicator(),
        ),
        error: (error, _) => Center(
          child: Text('Error loading envelopes: $error'),
        ),
      ),
    );
  }
}

class _EmptyEnvelopesState extends StatelessWidget {
  const _EmptyEnvelopesState();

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
              Icons.account_balance_wallet_outlined,
              size: 64,
              color: theme.colorScheme.outline,
            ),
            const SizedBox(height: Spacing.lg),
            Text(
              'No envelopes yet',
              style: theme.textTheme.titleMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: Spacing.sm),
            Text(
              'Create envelopes to organize your spending',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.outline,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: Spacing.xl),
            ElevatedButton.icon(
              onPressed: () => context.push(AppRoutes.envelopeCreate),
              icon: const Icon(Icons.add),
              label: const Text('Create Envelope'),
            ),
          ],
        ),
      ),
    );
  }
}
