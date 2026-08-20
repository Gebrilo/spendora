import 'package:flutter/material.dart';

import '../../../../core/theme/spacing.dart';

/// Scrollable body for an onboarding step that is one vertically centred column.
///
/// Used by the two short steps — welcome and messages. The other two are not
/// this shape: envelopes is a long list with a pinned total and button, alerts
/// is a list of switches with a pinned button, and both want their content to
/// start at the top and stay there.
///
/// ## Why a `ConstrainedBox` rather than `MainAxisAlignment.center` alone
///
/// A `Column` inside a `SingleChildScrollView` is handed an *unbounded* height,
/// so it shrinks to fit its children and there is no free space for
/// `mainAxisAlignment` to distribute. Setting `center` on it is silently a
/// no-op: the content lands hard against the top of the viewport with the whole
/// remainder empty below it, which on the first screen of a first run reads as
/// a half-finished page.
///
/// Both steps previously worked around this with a hand-tuned
/// `SizedBox(height: Spacing.section)` at the head of the column, which is a
/// guess at one screen height. Constraining the column to at least the
/// viewport's height gives `center` something real to divide, so the content is
/// actually centred, on every screen size, with no constant to re-tune.
///
/// Scrolling still behaves: the constraint is a *minimum*, so content taller
/// than the viewport — a long translation, a large font scale, or the keyboard
/// taking half the screen — grows past it and scrolls as usual.
class OnboardingStepBody extends StatelessWidget {
  /// Creates a centred, scrollable step body around [children].
  const OnboardingStepBody({super.key, required this.children});

  /// The column's children. Laid out with `CrossAxisAlignment.stretch`, so
  /// anything that should not be full-width needs its own [Center].
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    const EdgeInsets padding = EdgeInsets.all(Spacing.screenPadding);

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // An unbounded height would make the minimum infinite and blow up the
        // layout. It does not happen inside the container's PageView, but this
        // widget should not be the reason a future caller finds that out.
        final double available = constraints.hasBoundedHeight
            ? (constraints.maxHeight - padding.vertical).clamp(
                0.0,
                double.infinity,
              )
            : 0.0;

        return SingleChildScrollView(
          padding: padding,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: available),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        );
      },
    );
  }
}
