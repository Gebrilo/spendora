import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';

import 'package:spendora/core/theme/colors.dart';
import 'package:spendora/presentation/widgets/spendora_logo.dart';
import '../../../test_utils/test_helpers.dart';

/// A path that is deliberately not declared in pubspec.yaml, so `Image.asset`
/// is guaranteed to fail and `errorBuilder` is guaranteed to run.
const String _missingAsset = 'assets/icon/does_not_exist.png';

void main() {
  group('SpendoraLogo', () {
    testWidgets('renders at the requested size', (tester) async {
      await tester.pumpWidget(wrapWithMaterial(const SpendoraLogo(size: 96)));
      await tester.pumpAndSettle();

      expect(tester.getSize(find.byType(SpendoraLogo)), const Size(96, 96));
    });

    testWidgets('falls back to an icon when the asset cannot be resolved',
        (tester) async {
      await tester.pumpWidget(
        wrapWithMaterial(
          const SpendoraLogo(size: 48, assetPath: _missingAsset),
        ),
      );
      await tester.pumpAndSettle();

      final icon = tester.widget<Icon>(
        find.byIcon(Icons.account_balance_wallet_rounded),
      );
      expect(icon.color, AppColors.primary);
      expect(icon.size, 48);
      // The failure is absorbed by errorBuilder, not rethrown at the user.
      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.byType(SpendoraLogo)), const Size(48, 48));
    });

    testWidgets('exposes a semantic label', (tester) async {
      await tester.pumpWidget(wrapWithMaterial(const SpendoraLogo()));
      await tester.pumpAndSettle();

      expect(find.bySemanticsLabel('Spendora logo'), findsOneWidget);
    });

    testWidgets('keeps its semantic label on the fallback', (tester) async {
      await tester.pumpWidget(
        wrapWithMaterial(const SpendoraLogo(assetPath: _missingAsset)),
      );
      await tester.pumpAndSettle();

      expect(find.bySemanticsLabel('Spendora logo'), findsOneWidget);
    });
  });

  group('SpendoraLockup', () {
    testWidgets('renders at the requested height', (tester) async {
      await tester.pumpWidget(wrapWithMaterial(const SpendoraLockup(height: 56)));
      await tester.pumpAndSettle();

      expect(tester.getSize(find.byType(SpendoraLockup)).height, 56);
      expect(find.bySemanticsLabel('Spendora'), findsOneWidget);
    });

    testWidgets('falls back to the mark beside the wordmark', (tester) async {
      await tester.pumpWidget(
        wrapWithMaterial(
          const SpendoraLockup(height: 40, assetPath: _missingAsset),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.account_balance_wallet_rounded), findsOneWidget);
      expect(find.text('Spendora'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
  group('the bundled mark asset', () {
    /// Alpha of the pixel at [x],[y] in the asset at [path].
    Future<int> alphaAt(String path, int x, int y) async {
      final ByteData data = await rootBundle.load(path);
      final ui.Codec codec = await ui.instantiateImageCodec(
        data.buffer.asUint8List(),
      );
      final ui.FrameInfo frame = await codec.getNextFrame();
      final ByteData? pixels = await frame.image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      final int offset = (y * frame.image.width + x) * 4;
      return pixels!.getUint8(offset + 3);
    }

    test('is transparent at its corners, so it is not the launcher tile',
        () async {
      // The guard this file exists for. `spendora.png` and
      // `spendora_mark.png` both load, both show the same wallet, and both
      // look approximately right in a small screenshot -- so pointing
      // SpendoraLogo back at the launcher source would pass every other test
      // here while putting flat green wedges around the tile's rounded corners
      // on the first screen of a first run. The difference is decidable only
      // in the alpha channel: the launcher asset is RGB with no alpha at all
      // and its corners are solid #04AF54, and the App Store requires that of
      // an iOS icon, so it cannot simply be given one.
      final int corner = await alphaAt(kSpendoraMarkAsset, 0, 0);
      expect(
        corner,
        0,
        reason: 'the in-app mark must be cropped to the tile, not the '
            'full-bleed launcher square',
      );
    });

    test('is opaque at its centre, so the crop did not eat the artwork',
        () async {
      // The complement of the test above: an empty PNG would also have
      // transparent corners and would satisfy it perfectly.
      final ByteData data = await rootBundle.load(kSpendoraMarkAsset);
      final ui.Codec codec = await ui.instantiateImageCodec(
        data.buffer.asUint8List(),
      );
      final ui.Image image = (await codec.getNextFrame()).image;

      expect(
        await alphaAt(kSpendoraMarkAsset, image.width ~/ 2, image.height ~/ 2),
        255,
      );
    });
  });
}
