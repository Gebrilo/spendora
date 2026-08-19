import 'package:flutter/material.dart';

import '../../core/theme/colors.dart';
import '../../core/theme/typography.dart';
import '../../domain/value_objects/money.dart';

/// Styled text widget for displaying monetary amounts.
class MoneyText extends StatelessWidget {
  /// The money value to display.
  final Money money;

  /// Custom text style.
  final TextStyle? style;

  /// Whether to show the currency symbol.
  final bool showSymbol;

  /// Whether to show a sign (+/-) for positive amounts.
  final bool showSign;

  /// Whether to colorize based on positive/negative.
  final bool colorize;

  /// Color for positive amounts (if colorize is true).
  final Color? positiveColor;

  /// Color for negative amounts (if colorize is true).
  final Color? negativeColor;

  const MoneyText({
    super.key,
    required this.money,
    this.style,
    this.showSymbol = true,
    this.showSign = false,
    this.colorize = false,
    this.positiveColor,
    this.negativeColor,
  });

  @override
  Widget build(BuildContext context) {
    final baseStyle = style ?? MoneyTypography.inline;

    Color? textColor;
    if (colorize) {
      if (money.isNegative) {
        textColor = negativeColor ?? AppColors.expense;
      } else if (money.isPositive) {
        textColor = positiveColor ?? AppColors.income;
      }
    }

    return Text(
      money.format(
        showSymbol: showSymbol,
        showSign: showSign,
      ),
      style: baseStyle.copyWith(
        color: textColor ?? baseStyle.color,
      ),
    );
  }
}

/// Animated money text that smoothly transitions between values.
class AnimatedMoneyText extends StatelessWidget {
  final Money money;
  final TextStyle? style;
  final bool showSymbol;
  final Duration duration;

  const AnimatedMoneyText({
    super.key,
    required this.money,
    this.style,
    this.showSymbol = true,
    this.duration = const Duration(milliseconds: 300),
  });

  @override
  Widget build(BuildContext context) {
    final baseStyle = style ?? MoneyTypography.displayMedium;

    return TweenAnimationBuilder<int>(
      tween: IntTween(begin: 0, end: money.minorUnits),
      duration: duration,
      builder: (context, value, child) {
        final animatedMoney = Money.fromMinor(value, money.currency);
        return Text(
          animatedMoney.format(showSymbol: showSymbol),
          style: baseStyle,
        );
      },
    );
  }
}

/// Money display with label above or below.
class LabeledMoneyText extends StatelessWidget {
  final String label;
  final Money money;
  final TextStyle? labelStyle;
  final TextStyle? moneyStyle;
  final bool labelAbove;
  final CrossAxisAlignment alignment;

  const LabeledMoneyText({
    super.key,
    required this.label,
    required this.money,
    this.labelStyle,
    this.moneyStyle,
    this.labelAbove = true,
    this.alignment = CrossAxisAlignment.start,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    final labelWidget = Text(
      label,
      style: labelStyle ??
          theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
    );

    final moneyWidget = MoneyText(
      money: money,
      style: moneyStyle ?? MoneyTypography.displaySmall,
    );

    return Column(
      crossAxisAlignment: alignment,
      mainAxisSize: MainAxisSize.min,
      children: labelAbove
          ? [labelWidget, const SizedBox(height: 4), moneyWidget]
          : [moneyWidget, const SizedBox(height: 4), labelWidget],
    );
  }
}
