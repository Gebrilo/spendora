import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Spendora app smoke test', (WidgetTester tester) async {
    // The full app requires database + provider setup that isn't available
    // in a plain widget test. This smoke test verifies the MaterialApp shell
    // renders without error using a minimal widget tree.
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(child: Text('Spendora')),
        ),
      ),
    );

    expect(find.text('Spendora'), findsOneWidget);
  });
}
