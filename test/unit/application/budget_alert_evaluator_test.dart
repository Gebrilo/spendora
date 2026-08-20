import 'package:flutter_test/flutter_test.dart';
import 'package:spendora/application/services/notifications/budget_alert_evaluator.dart';
import 'package:spendora/domain/enums/envelope_kind.dart';

void main() {
  group('evaluateBudgetAlert', () {
    BudgetAlertLevel? evaluate({
      required double usedPercentage,
      required int lastLevel,
      int warnPercent = 80,
    }) {
      return evaluateBudgetAlert(
        usedPercentage: usedPercentage,
        lastAnnouncedLevel: lastLevel,
        warnPercent: warnPercent,
      );
    }

    test('says nothing below the warning threshold', () {
      expect(evaluate(usedPercentage: 0, lastLevel: 0), isNull);
      expect(evaluate(usedPercentage: 79.9, lastLevel: 0), isNull);
    });

    test('warns on first crossing of the threshold', () {
      expect(evaluate(usedPercentage: 80, lastLevel: 0), BudgetAlertLevel.nearingBudget);
      expect(evaluate(usedPercentage: 95, lastLevel: 0), BudgetAlertLevel.nearingBudget);
    });

    test('does not repeat a warning already announced', () {
      expect(evaluate(usedPercentage: 85, lastLevel: 80), isNull);
      expect(evaluate(usedPercentage: 99, lastLevel: 80), isNull);
    });

    test('announces overspend even after a warning', () {
      expect(evaluate(usedPercentage: 100, lastLevel: 80), BudgetAlertLevel.overspent);
      expect(evaluate(usedPercentage: 140, lastLevel: 80), BudgetAlertLevel.overspent);
    });

    test('jumps straight to overspend when a single spend blows the budget', () {
      expect(evaluate(usedPercentage: 120, lastLevel: 0), BudgetAlertLevel.overspent);
    });

    test('does not repeat an overspend announcement', () {
      expect(evaluate(usedPercentage: 150, lastLevel: 100), isNull);
    });

    test('re-warns after a refund drops spending back below threshold', () {
      expect(evaluate(usedPercentage: 60, lastLevel: 100), isNull);
      expect(evaluate(usedPercentage: 85, lastLevel: 0), BudgetAlertLevel.nearingBudget);
    });

    test('honours a custom warning percentage', () {
      expect(evaluate(usedPercentage: 55, lastLevel: 0, warnPercent: 50), BudgetAlertLevel.nearingBudget);
      expect(evaluate(usedPercentage: 55, lastLevel: 0, warnPercent: 90), isNull);
    });

    test('an unbudgeted envelope never warns', () {
      expect(evaluate(usedPercentage: 0, lastLevel: 0), isNull);
    });
  });

  group('resetLevelFor', () {
    test('clears the level once usage falls back under the threshold', () {
      expect(resetLevelFor(usedPercentage: 10, warnPercent: 80), 0);
      expect(resetLevelFor(usedPercentage: 79, warnPercent: 80), 0);
    });

    test('keeps the level while usage is still high', () {
      expect(resetLevelFor(usedPercentage: 85, warnPercent: 80), isNull);
      expect(resetLevelFor(usedPercentage: 120, warnPercent: 80), isNull);
    });
  });

  // --- Hardening -----------------------------------------------------------
  //
  // `warnPercent` reaches the evaluator from
  // `UserPreferences.envelopeWarnPercent`, which is read out of SQLite without
  // clamping, so it is untrusted. `usedPercentage` is a raw double from
  // `Envelope.usedPercentage` and `lastAnnouncedLevel` is a raw INTEGER
  // column, so neither can be assumed sane either. None of the guards below
  // may disturb the behaviour the groups above pin down.

  group('normalizeWarnPercent', () {
    test('leaves usable thresholds alone', () {
      expect(normalizeWarnPercent(1), 1);
      expect(normalizeWarnPercent(50), 50);
      expect(normalizeWarnPercent(80), 80);
      expect(normalizeWarnPercent(99), 99);
    });

    test('pulls a too-eager threshold up to the lower bound', () {
      expect(normalizeWarnPercent(0), minWarnPercent);
      expect(normalizeWarnPercent(-1), minWarnPercent);
      expect(normalizeWarnPercent(-250), minWarnPercent);
    });

    test('pulls a too-lazy threshold down to the upper bound', () {
      expect(normalizeWarnPercent(100), maxWarnPercent);
      expect(normalizeWarnPercent(250), maxWarnPercent);
    });

    test('the bounds keep the warning band clear of the overspent band', () {
      expect(minWarnPercent, greaterThan(0));
      expect(maxWarnPercent, lessThan(BudgetAlertLevel.overspent.storedLevel));
    });
  });

  group('untrusted warnPercent', () {
    test('a zero threshold still never warns on an untouched envelope', () {
      expect(
        evaluateBudgetAlert(
          usedPercentage: 0,
          lastAnnouncedLevel: 0,
          warnPercent: 0,
        ),
        isNull,
      );
    });

    test('a negative threshold still never warns on an untouched envelope', () {
      expect(
        evaluateBudgetAlert(
          usedPercentage: 0,
          lastAnnouncedLevel: 0,
          warnPercent: -40,
        ),
        isNull,
      );
    });

    test('a zero threshold warns once anything has actually been spent', () {
      expect(
        evaluateBudgetAlert(
          usedPercentage: 1,
          lastAnnouncedLevel: 0,
          warnPercent: 0,
        ),
        BudgetAlertLevel.nearingBudget,
      );
    });

    test('overspent wins when the threshold collides with it at 100', () {
      expect(
        evaluateBudgetAlert(
          usedPercentage: 100,
          lastAnnouncedLevel: 0,
          warnPercent: 100,
        ),
        BudgetAlertLevel.overspent,
      );
      expect(
        evaluateBudgetAlert(
          usedPercentage: 100,
          lastAnnouncedLevel: 80,
          warnPercent: 100,
        ),
        BudgetAlertLevel.overspent,
      );
    });

    test('a threshold of 100 still warns just under the line', () {
      expect(
        evaluateBudgetAlert(
          usedPercentage: 99,
          lastAnnouncedLevel: 0,
          warnPercent: 100,
        ),
        BudgetAlertLevel.nearingBudget,
      );
      expect(
        evaluateBudgetAlert(
          usedPercentage: 98,
          lastAnnouncedLevel: 0,
          warnPercent: 100,
        ),
        isNull,
      );
    });

    test('a threshold above 100 behaves like one of 99', () {
      expect(
        evaluateBudgetAlert(
          usedPercentage: 99,
          lastAnnouncedLevel: 0,
          warnPercent: 400,
        ),
        BudgetAlertLevel.nearingBudget,
      );
      expect(
        evaluateBudgetAlert(
          usedPercentage: 100,
          lastAnnouncedLevel: 0,
          warnPercent: 400,
        ),
        BudgetAlertLevel.overspent,
      );
    });

    test('a warning always stores level 80, whatever the threshold', () {
      for (final warnPercent in <int>[-5, 0, 50, 80, 95, 100, 250]) {
        final alert = evaluateBudgetAlert(
          usedPercentage: 99.5,
          lastAnnouncedLevel: 0,
          warnPercent: warnPercent,
        );
        expect(alert, BudgetAlertLevel.nearingBudget, reason: '$warnPercent');
        expect(alert!.storedLevel, 80, reason: '$warnPercent');
      }
    });

    test('resetLevelFor clamps the threshold the same way', () {
      expect(resetLevelFor(usedPercentage: 0, warnPercent: 0), 0);
      expect(resetLevelFor(usedPercentage: 0.5, warnPercent: -40), 0);
      expect(resetLevelFor(usedPercentage: 1, warnPercent: 0), isNull);
      expect(resetLevelFor(usedPercentage: 98, warnPercent: 100), 0);
      expect(resetLevelFor(usedPercentage: 99, warnPercent: 100), isNull);
      expect(resetLevelFor(usedPercentage: 99, warnPercent: 400), isNull);
    });
  });

  group('untrusted usedPercentage', () {
    test('a non-finite percentage never raises an alert', () {
      for (final used in <double>[
        double.nan,
        double.infinity,
        double.negativeInfinity,
      ]) {
        for (final lastLevel in <int>[0, 80, 100]) {
          expect(
            evaluateBudgetAlert(
              usedPercentage: used,
              lastAnnouncedLevel: lastLevel,
              warnPercent: 80,
            ),
            isNull,
            reason: '$used / $lastLevel',
          );
        }
      }
    });

    test('a non-finite percentage never discards the stored level', () {
      expect(
        resetLevelFor(usedPercentage: double.nan, warnPercent: 80),
        isNull,
      );
      expect(
        resetLevelFor(usedPercentage: double.infinity, warnPercent: 80),
        isNull,
      );
      expect(
        resetLevelFor(usedPercentage: double.negativeInfinity, warnPercent: 80),
        isNull,
      );
    });

    test('a negative percentage never raises an alert', () {
      for (final used in <double>[-0.0, -1, -75, -500]) {
        expect(
          evaluateBudgetAlert(
            usedPercentage: used,
            lastAnnouncedLevel: 0,
            warnPercent: 80,
          ),
          isNull,
          reason: '$used',
        );
      }
    });

    test('a percentage a hair under a band stays out of it', () {
      // The comparisons are >=, so the value just below must fall short.
      expect(
        evaluateBudgetAlert(
          usedPercentage: 79.999999999,
          lastAnnouncedLevel: 0,
          warnPercent: 80,
        ),
        isNull,
      );
      expect(resetLevelFor(usedPercentage: 79.999999999, warnPercent: 80), 0);
      expect(
        evaluateBudgetAlert(
          usedPercentage: 99.999999999,
          lastAnnouncedLevel: 80,
          warnPercent: 80,
        ),
        isNull,
      );
    });

    test('a negative percentage clears the stored level', () {
      expect(resetLevelFor(usedPercentage: -1, warnPercent: 80), 0);
      expect(resetLevelFor(usedPercentage: -500, warnPercent: 80), 0);
    });
  });

  group('untrusted lastAnnouncedLevel', () {
    test('a negative stored level counts as nothing announced', () {
      expect(
        evaluateBudgetAlert(
          usedPercentage: 85,
          lastAnnouncedLevel: -5,
          warnPercent: 80,
        ),
        BudgetAlertLevel.nearingBudget,
      );
      expect(
        evaluateBudgetAlert(
          usedPercentage: 120,
          lastAnnouncedLevel: -5,
          warnPercent: 80,
        ),
        BudgetAlertLevel.overspent,
      );
    });

    test('an unknown stored level is read by severity', () {
      // 50 sits below the nearing marker: the warning was never announced.
      expect(
        evaluateBudgetAlert(
          usedPercentage: 85,
          lastAnnouncedLevel: 50,
          warnPercent: 80,
        ),
        BudgetAlertLevel.nearingBudget,
      );
      // 90 sits at or above it, so it was.
      expect(
        evaluateBudgetAlert(
          usedPercentage: 85,
          lastAnnouncedLevel: 90,
          warnPercent: 80,
        ),
        isNull,
      );
      // ...but 90 is still below the overspent marker.
      expect(
        evaluateBudgetAlert(
          usedPercentage: 120,
          lastAnnouncedLevel: 90,
          warnPercent: 80,
        ),
        BudgetAlertLevel.overspent,
      );
    });

    test('the nearing marker is read at its exact boundary', () {
      // 79 is one short of the marker: the warning has not been announced.
      expect(
        evaluateBudgetAlert(
          usedPercentage: 85,
          lastAnnouncedLevel: 79,
          warnPercent: 80,
        ),
        BudgetAlertLevel.nearingBudget,
      );
      // 80 is the marker itself, and 81 is past it: it has.
      expect(
        evaluateBudgetAlert(
          usedPercentage: 85,
          lastAnnouncedLevel: 80,
          warnPercent: 80,
        ),
        isNull,
      );
      expect(
        evaluateBudgetAlert(
          usedPercentage: 85,
          lastAnnouncedLevel: 81,
          warnPercent: 80,
        ),
        isNull,
      );
    });

    test('the overspent marker is read at its exact boundary', () {
      expect(
        evaluateBudgetAlert(
          usedPercentage: 120,
          lastAnnouncedLevel: 99,
          warnPercent: 80,
        ),
        BudgetAlertLevel.overspent,
      );
      expect(
        evaluateBudgetAlert(
          usedPercentage: 120,
          lastAnnouncedLevel: 100,
          warnPercent: 80,
        ),
        isNull,
      );
      expect(
        evaluateBudgetAlert(
          usedPercentage: 120,
          lastAnnouncedLevel: 101,
          warnPercent: 80,
        ),
        isNull,
      );
    });

    test('an absurd stored level suppresses alerts but self-heals', () {
      expect(
        evaluateBudgetAlert(
          usedPercentage: 85,
          lastAnnouncedLevel: 9999,
          warnPercent: 80,
        ),
        isNull,
      );
      expect(
        evaluateBudgetAlert(
          usedPercentage: 150,
          lastAnnouncedLevel: 9999,
          warnPercent: 80,
        ),
        isNull,
      );
      // Dropping back under the threshold clears it, and alerts resume.
      expect(resetLevelFor(usedPercentage: 20, warnPercent: 80), 0);
      expect(
        evaluateBudgetAlert(
          usedPercentage: 85,
          lastAnnouncedLevel: 0,
          warnPercent: 80,
        ),
        BudgetAlertLevel.nearingBudget,
      );
    });
  });

  group('evaluateBudgetAlert and resetLevelFor agree', () {
    test('the threshold splits usage cleanly, in both directions', () {
      // Both halves of the risk, not just one. Disjointness ("the level is
      // never cleared while an alert would fire") rules out the
      // notification-per-purchase bug; totality ("under the threshold the
      // level is always cleared, and a fresh crossing above it always
      // alerts") rules out alerts going quiet altogether.
      var combinations = 0;

      for (final warnPercent in <int>[-5, 0, 1, 50, 80, 95, 99, 100, 250]) {
        final effective = normalizeWarnPercent(warnPercent);

        for (var tenths = -50; tenths <= 1500; tenths++) {
          final used = tenths / 10;
          final reason = 'used $used / warnPercent $warnPercent';
          final reset = resetLevelFor(
            usedPercentage: used,
            warnPercent: warnPercent,
          );
          final alert = evaluateBudgetAlert(
            usedPercentage: used,
            lastAnnouncedLevel: 0,
            warnPercent: warnPercent,
          );

          if (used < effective) {
            expect(reset, 0, reason: reason);
            expect(alert, isNull, reason: reason);
          } else {
            expect(reset, isNull, reason: reason);
            expect(alert, isNotNull, reason: reason);
          }
          combinations++;
        }
      }

      expect(combinations, 9 * 1551);
    });
  });

  group('the de-duplication contract Task 8 must follow', () {
    test('a run of transactions announces each crossing exactly once', () {
      const warnPercent = 80;
      var storedLevel = 0;
      final announced = <BudgetAlertLevel>[];

      for (final used in <double>[10, 50, 79, 80, 85, 99, 100, 130, 40, 90]) {
        final alert = evaluateBudgetAlert(
          usedPercentage: used,
          lastAnnouncedLevel: storedLevel,
          warnPercent: warnPercent,
        );
        if (alert != null) {
          announced.add(alert);
          storedLevel = alert.storedLevel;
        } else {
          final reset = resetLevelFor(
            usedPercentage: used,
            warnPercent: warnPercent,
          );
          if (reset != null) storedLevel = reset;
        }
      }

      expect(announced, <BudgetAlertLevel>[
        BudgetAlertLevel.nearingBudget,
        BudgetAlertLevel.overspent,
        BudgetAlertLevel.nearingBudget,
      ]);
      expect(storedLevel, 80);
    });

    test('re-evaluating the same usage after storing says nothing', () {
      for (final used in <double>[80, 95, 100, 200]) {
        final first = evaluateBudgetAlert(
          usedPercentage: used,
          lastAnnouncedLevel: 0,
          warnPercent: 80,
        );
        expect(first, isNotNull, reason: '$used');
        expect(
          evaluateBudgetAlert(
            usedPercentage: used,
            lastAnnouncedLevel: first!.storedLevel,
            warnPercent: 80,
          ),
          isNull,
          reason: '$used',
        );
      }
    });
  });

  group('the envelope kind', () {
    test('a savings envelope is never graded, at any usage', () {
      // Every figure that produces an alert for a spending envelope, all the
      // way past the overspent band. "You have overspent your holiday fund"
      // is the outcome this guard exists to make impossible.
      for (final used in <double>[0.1, 50, 80, 99.9, 100, 250]) {
        expect(
          evaluateBudgetAlert(
            usedPercentage: used,
            lastAnnouncedLevel: 0,
            warnPercent: 80,
            kind: EnvelopeKind.savings,
          ),
          isNull,
          reason: '\$used',
        );
      }
    });

    test('the same figures alert for a spending envelope', () {
      // The control for the test above: proves those inputs are ones that
      // genuinely would have alerted, so the nulls come from the kind.
      expect(
        evaluateBudgetAlert(
          usedPercentage: 100,
          lastAnnouncedLevel: 0,
          warnPercent: 80,
          kind: EnvelopeKind.spending,
        ),
        BudgetAlertLevel.overspent,
      );
      expect(
        evaluateBudgetAlert(
          usedPercentage: 85,
          lastAnnouncedLevel: 0,
          warnPercent: 80,
          kind: EnvelopeKind.spending,
        ),
        BudgetAlertLevel.nearingBudget,
      );
    });

    test('omitting the kind grades as spending', () {
      // Every call site that predates savings envelopes relies on this, and
      // the safe default is the one that keeps alerting.
      expect(
        evaluateBudgetAlert(
          usedPercentage: 100,
          lastAnnouncedLevel: 0,
          warnPercent: 80,
        ),
        BudgetAlertLevel.overspent,
      );
    });

    test('a low warn percent cannot drag a savings envelope into an alert',
        () {
      // A hostile or legacy threshold is clamped to 1, which would otherwise
      // alert on the very first piastre withdrawn.
      expect(
        evaluateBudgetAlert(
          usedPercentage: 1,
          lastAnnouncedLevel: 0,
          warnPercent: 0,
          kind: EnvelopeKind.savings,
        ),
        isNull,
      );
      expect(
        evaluateBudgetAlert(
          usedPercentage: 1,
          lastAnnouncedLevel: 0,
          warnPercent: 0,
          kind: EnvelopeKind.spending,
        ),
        BudgetAlertLevel.nearingBudget,
      );
    });
  });
}
