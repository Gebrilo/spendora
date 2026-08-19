import 'package:flutter/material.dart';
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
}
