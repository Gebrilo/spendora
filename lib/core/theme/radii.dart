import 'package:flutter/material.dart';

/// Border radius scale for consistent corner rounding.
abstract class Radii {
  /// No radius
  static const double none = 0;

  /// 4px - Subtle rounding
  static const double xs = 4;

  /// 8px - Small rounding
  static const double sm = 8;

  /// 12px - Medium rounding (cards, buttons)
  static const double md = 12;

  /// 16px - Large rounding
  static const double lg = 16;

  /// 20px - Extra large rounding
  static const double xl = 20;

  /// 24px - Very large rounding
  static const double xxl = 24;

  /// Full/pill shape
  static const double full = 999;

  // Pre-built BorderRadius objects

  /// No radius
  static const BorderRadius borderNone = BorderRadius.zero;

  /// 4px radius all corners
  static const BorderRadius borderXs = BorderRadius.all(Radius.circular(xs));

  /// 8px radius all corners
  static const BorderRadius borderSm = BorderRadius.all(Radius.circular(sm));

  /// 12px radius all corners
  static const BorderRadius borderMd = BorderRadius.all(Radius.circular(md));

  /// 16px radius all corners
  static const BorderRadius borderLg = BorderRadius.all(Radius.circular(lg));

  /// 20px radius all corners
  static const BorderRadius borderXl = BorderRadius.all(Radius.circular(xl));

  /// Full/pill radius
  static const BorderRadius borderFull = BorderRadius.all(Radius.circular(full));
}
