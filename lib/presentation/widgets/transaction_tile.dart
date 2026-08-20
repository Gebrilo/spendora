import 'package:flutter/material.dart';

import '../../core/constants/transaction_labels.dart';
import '../../core/theme/colors.dart';
import '../../core/theme/radii.dart';
import '../../core/theme/spacing.dart';
import '../../core/theme/typography.dart';
import '../../domain/entities/transaction.dart';
import '../../domain/enums/transaction_type.dart';
import 'money_text.dart';

/// List tile for displaying a transaction.
class TransactionTile extends StatelessWidget {
  /// The transaction to display.
  final Transaction transaction;

  /// Callback when tile is tapped.
  final VoidCallback? onTap;

  /// Whether to show the date.
  final bool showDate;

  const TransactionTile({
    super.key,
    required this.transaction,
    this.onTap,
    this.showDate = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isExpense = transaction.isExpense;
    final isIncome = transaction.isIncome;
    final needsReview = transaction.needsReview;

    final iconData = _getTransactionIcon(transaction.transactionType);
    final iconColor = _getIconColor(transaction);
    final amountColor = isIncome
        ? AppColors.income
        : isExpense
            ? theme.colorScheme.onSurface
            : AppColors.transfer;

    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: Spacing.screenPadding,
          vertical: Spacing.md,
        ),
        child: Row(
          children: [
            // Icon
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: iconColor.withOpacity(0.1),
                borderRadius: Radii.borderSm,
              ),
              child: Stack(
                children: [
                  Center(
                    child: Icon(iconData, color: iconColor, size: 22),
                  ),
                  if (needsReview)
                    Positioned(
                      right: 0,
                      top: 0,
                      child: Container(
                        width: 12,
                        height: 12,
                        decoration: BoxDecoration(
                          color: AppColors.warning,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: theme.colorScheme.surface,
                            width: 2,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: Spacing.md),

            // Details
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    transaction.displayMerchant,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _getSubtitle(transaction, showDate),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),

            // Amount
            MoneyText(
              // signedAmount, not amount: amount is stored as an unsigned
              // magnitude, so showSign would render every outflow as "+".
              money: transaction.signedAmount,
              style: MoneyTypography.inline.copyWith(
                color: amountColor,
                fontWeight: FontWeight.w600,
              ),
              showSign: true,
            ),
          ],
        ),
      ),
    );
  }

  IconData _getTransactionIcon(TransactionType type) {
    switch (type) {
      case TransactionType.purchase:
        return Icons.shopping_cart;
      case TransactionType.income:
        return Icons.payments;
      case TransactionType.atmWithdrawal:
        return Icons.local_atm;
      case TransactionType.transfer:
        return Icons.swap_horiz;
      case TransactionType.refund:
        return Icons.replay;
      case TransactionType.bankFee:
        return Icons.receipt_long;
      case TransactionType.cashExpense:
        return Icons.money_off;
      case TransactionType.adjustment:
        return Icons.tune;
      case TransactionType.unknown:
        return Icons.help_outline;
    }
  }

  Color _getIconColor(Transaction transaction) {
    if (transaction.isIncome) return AppColors.income;
    if (transaction.isExpense) return AppColors.expense;
    if (transaction.isTransfer) return AppColors.transfer;
    return AppColors.info;
  }

  /// Builds the second line: what kind of transaction this is, and whether the
  /// user still has to do something about it.
  ///
  /// The review marker leads rather than trails. The line is a single ellipsized
  /// row, so anything at the end is the first thing a narrow screen drops - and
  /// "this import could not be placed in an envelope" is precisely the part that
  /// must survive. The warning dot on the icon says the same thing wordlessly;
  /// this spells it out, so an SMS import that landed in the review inbox reads
  /// as waiting for the user instead of as an ordinary confirmed purchase.
  String _getSubtitle(Transaction transaction, bool showDate) {
    final parts = <String>[];

    if (transaction.needsReview) {
      parts.add(TransactionLabels.needsReview);
    }

    parts.add(transaction.transactionType.displayName);

    if (showDate) {
      parts.add(_formatDate(transaction.transactionDate));
    }

    return parts.join(' · ');
  }

  String _formatDate(DateTime date) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final transactionDay = DateTime(date.year, date.month, date.day);

    if (transactionDay == today) {
      return 'Today';
    } else if (transactionDay == today.subtract(const Duration(days: 1))) {
      return 'Yesterday';
    } else {
      return '${date.day}/${date.month}';
    }
  }
}

/// Compact transaction tile for lists with limited space.
class CompactTransactionTile extends StatelessWidget {
  final Transaction transaction;
  final VoidCallback? onTap;

  const CompactTransactionTile({
    super.key,
    required this.transaction,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isIncome = transaction.isIncome;
    final amountColor = isIncome ? AppColors.income : theme.colorScheme.onSurface;

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: Spacing.screenPadding,
          vertical: Spacing.sm,
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                transaction.displayMerchant,
                style: theme.textTheme.bodyMedium,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            MoneyText(
              // See TransactionTile: amount is an unsigned magnitude.
              money: transaction.signedAmount,
              style: MoneyTypography.inlineSmall.copyWith(
                color: amountColor,
              ),
              showSign: true,
            ),
          ],
        ),
      ),
    );
  }
}
