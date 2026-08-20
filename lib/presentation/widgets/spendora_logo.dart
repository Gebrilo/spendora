import 'package:flutter/material.dart';

import '../../core/theme/colors.dart';

/// The square Spendora mark for use *inside* the app, bundled from
/// `assets/icon/`.
///
/// Deliberately not `spendora.png`. That file is the launcher source: the
/// rounded tile composited onto a full-bleed flat `#04AF54` square, with no
/// alpha channel, because a launcher icon has to fill its frame and the App
/// Store rejects an iOS icon that carries alpha. Drawn on a page instead of in
/// a launcher grid, that flat square reads as four green wedges around the
/// tile's rounded corners -- the artwork looks mis-cropped, which on the first
/// screen of a first run is the worst place for it.
///
/// This asset is the same tile cropped to its own edges with transparency
/// preserved, so it sits on whatever the page background happens to be. It is
/// derived from `spendora_foreground.png` (the adaptive-icon layer) with the
/// 66% safe-zone padding removed, so `size` means the size of the mark rather
/// than the size of a frame the mark is floating in.
const String kSpendoraMarkAsset = 'assets/icon/spendora_mark.png';

/// The horizontal Spendora lockup (mark + wordmark), bundled from
/// `assets/icon/`.
const String kSpendoraLockupAsset = 'assets/icon/spendora_lockup.png';

/// The Spendora mark, sized to [size].
///
/// The mark is square, so [size] is both its width and its height.
///
/// If the asset cannot be resolved the widget degrades to
/// [Icons.account_balance_wallet_rounded] in [AppColors.primary] instead of
/// throwing. That matters: this renders on the onboarding welcome step, the
/// very first screen a new user sees, and a dropped asset declaration or a
/// future asset rename must not turn it into a red error box.
class SpendoraLogo extends StatelessWidget {
  /// Width and height of the mark, in logical pixels.
  final double size;

  /// Label announced by screen readers.
  final String semanticLabel;

  /// Asset to render. Defaults to [kSpendoraMarkAsset]; overridable so tests
  /// can point at a missing asset and prove the fallback engages.
  final String assetPath;

  const SpendoraLogo({
    super.key,
    this.size = 72,
    this.semanticLabel = 'Spendora logo',
    this.assetPath = kSpendoraMarkAsset,
  });

  @override
  Widget build(BuildContext context) {
    return Image.asset(
      assetPath,
      width: size,
      height: size,
      fit: BoxFit.contain,
      semanticLabel: semanticLabel,
      errorBuilder: (context, error, stackTrace) => Icon(
        Icons.account_balance_wallet_rounded,
        size: size,
        color: AppColors.primary,
        semanticLabel: semanticLabel,
      ),
    );
  }
}

/// The horizontal Spendora lockup: the mark next to the "Spendora" wordmark.
///
/// A separate widget rather than a variant of [SpendoraLogo] because the two
/// assets do not share a shape. The mark is square, so one `size` sets both
/// dimensions; the lockup is roughly 3:1, so the only dimension a caller can
/// sensibly pin is its [height] with the width following from the artwork. A
/// single `size` argument would mean two different things depending on the
/// variant, which is exactly the ambiguity an enum or a named constructor
/// would hide.
///
/// The fallback keeps the wordmark's meaning: an icon beside the word
/// "Spendora", rather than silently dropping to a bare mark.
class SpendoraLockup extends StatelessWidget {
  /// Height of the lockup, in logical pixels. The width follows the artwork's
  /// aspect ratio.
  final double height;

  /// Label announced by screen readers.
  final String semanticLabel;

  /// Asset to render. Defaults to [kSpendoraLockupAsset]; overridable so tests
  /// can point at a missing asset and prove the fallback engages.
  final String assetPath;

  const SpendoraLockup({
    super.key,
    this.height = 40,
    this.semanticLabel = 'Spendora',
    this.assetPath = kSpendoraLockupAsset,
  });

  @override
  Widget build(BuildContext context) {
    return Image.asset(
      assetPath,
      height: height,
      fit: BoxFit.contain,
      semanticLabel: semanticLabel,
      errorBuilder: (context, error, stackTrace) => Row(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.account_balance_wallet_rounded,
            size: height,
            color: AppColors.primary,
          ),
          SizedBox(width: height * 0.2),
          Text(
            'Spendora',
            style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  color: AppColors.primary,
                  fontWeight: FontWeight.w700,
                ),
          ),
        ],
      ),
    );
  }
}
