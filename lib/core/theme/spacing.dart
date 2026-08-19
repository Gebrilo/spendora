/// Spacing scale for consistent layout spacing.
///
/// Based on a 4px grid system for pixel-perfect alignment.
abstract class Spacing {
  /// 4px - Tightest spacing
  static const double xs = 4;

  /// 8px - Small spacing
  static const double sm = 8;

  /// 12px - Small-medium spacing
  static const double md = 12;

  /// 16px - Medium spacing (default)
  static const double lg = 16;

  /// 20px - Medium-large spacing
  static const double xl = 20;

  /// 24px - Large spacing
  static const double xxl = 24;

  /// 32px - Extra large spacing
  static const double xxxl = 32;

  /// 40px - Section spacing
  static const double section = 40;

  /// 48px - Large section spacing
  static const double sectionLg = 48;

  /// 64px - Page-level spacing
  static const double page = 64;

  /// Screen edge padding
  static const double screenPadding = 16;

  /// Card internal padding
  static const double cardPadding = 16;

  /// List item spacing
  static const double listItemSpacing = 12;

  /// Minimum tap target size (48px for accessibility)
  static const double minTapTarget = 48;
}
