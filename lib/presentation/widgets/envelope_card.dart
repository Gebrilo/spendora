import 'package:flutter/material.dart';

import '../../core/theme/colors.dart';
import '../../core/theme/radii.dart';
import '../../core/theme/spacing.dart';
import '../../core/theme/typography.dart';
import '../../domain/entities/envelope.dart';
import 'envelope_icons.dart';
import 'money_text.dart';

/// Card displaying envelope summary information.
class EnvelopeCard extends StatelessWidget {
  /// The envelope to display.
  final Envelope envelope;

  /// Color index for theming.
  final int colorIndex;

  /// Whether to show detailed information.
  final bool showDetails;

  /// Callback when card is tapped.
  final VoidCallback? onTap;

  const EnvelopeCard({
    super.key,
    required this.envelope,
    this.colorIndex = 0,
    this.showDetails = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = AppColors.getEnvelopeColor(colorIndex);
    final progress = envelope.usedPercentage / 100;
    final isOverspent = envelope.isOverspent;

    return InkWell(
      onTap: onTap,
      borderRadius: Radii.borderMd,
      child: Container(
        padding: const EdgeInsets.all(Spacing.lg),
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          borderRadius: Radii.borderMd,
          border: Border.all(
            color: theme.colorScheme.outlineVariant,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                // Icon
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: color.withOpacity(0.1),
                    borderRadius: Radii.borderSm,
                  ),
                  child: Icon(
                    envelopeIconData(envelope.icon),
                    color: color,
                    size: 20,
                  ),
                ),
                const SizedBox(width: Spacing.md),

                // Name and remaining
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        envelope.name,
                        style: theme.textTheme.titleSmall,
                      ),
                      const SizedBox(height: 2),
                      MoneyText(
                        money: envelope.availableAmount,
                        style: MoneyTypography.inlineSmall.copyWith(
                          color: isOverspent
                              ? AppColors.expense
                              : theme.colorScheme.onSurfaceVariant,
                        ),
                        showSymbol: true,
                      ),
                    ],
                  ),
                ),

                // Percentage
                Text(
                  '${envelope.usedPercentage.toStringAsFixed(0)}%',
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: isOverspent
                        ? AppColors.expense
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),

            const SizedBox(height: Spacing.md),

            // Progress bar
            ClipRRect(
              borderRadius: Radii.borderFull,
              child: LinearProgressIndicator(
                value: progress.clamp(0.0, 1.0),
                backgroundColor: color.withOpacity(0.1),
                valueColor: AlwaysStoppedAnimation(
                  isOverspent ? AppColors.expense : color,
                ),
                minHeight: 6,
              ),
            ),

            // Detailed info
            if (showDetails) ...[
              const SizedBox(height: Spacing.md),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  _DetailItem(
                    label: 'Allocated',
                    money: envelope.allocatedAmount,
                    theme: theme,
                  ),
                  _DetailItem(
                    label: 'Spent',
                    money: envelope.spentAmount,
                    theme: theme,
                  ),
                  _DetailItem(
                    label: 'Remaining',
                    money: envelope.availableAmount,
                    theme: theme,
                    isHighlighted: true,
                    color: isOverspent ? AppColors.expense : color,
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _DetailItem extends StatelessWidget {
  final String label;
  final dynamic money;
  final ThemeData theme;
  final bool isHighlighted;
  final Color? color;

  const _DetailItem({
    required this.label,
    required this.money,
    required this.theme,
    this.isHighlighted = false,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 2),
        MoneyText(
          money: money,
          style: MoneyTypography.inlineSmall.copyWith(
            color: isHighlighted
                ? color ?? theme.colorScheme.primary
                : theme.colorScheme.onSurface,
            fontWeight: isHighlighted ? FontWeight.w600 : FontWeight.w500,
          ),
          showSymbol: false,
        ),
      ],
    );
  }
}
