import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  const bannerKey = ValueKey('identity_warning_banner');
  const reviewKey = ValueKey('identity_warning_review');

  testBothViewports('renders single-member warning and fires onReview', (
    tester,
    size,
  ) async {
    var reviewed = 0;
    await pumpAt(
      tester,
      Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: QuarkIdentityWarningBanner(
            memberNames: const ['Bob'],
            onReview: () => reviewed++,
          ),
        ),
      ),
      size: size,
    );

    expect(find.byKey(bannerKey), findsOneWidget);
    expect(find.text("Bob's identity key changed"), findsOneWidget);
    expect(
      find.text(QuarkIdentityWarningBanner.bodyFor(const ['Bob'])),
      findsOneWidget,
    );
    await tester.tap(find.byKey(reviewKey));
    expect(reviewed, 1);
    expect(tester.takeException(), isNull);
    await expectTapTargetGuidelines(tester);
  });

  testBothViewports('summarizes multiple mismatched members cleanly', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      Align(
        alignment: Alignment.bottomCenter,
        child: QuarkIdentityWarningBanner(
          memberNames: const ['Bob', 'Carol', 'Dave'],
          onReview: () {},
        ),
      ),
      size: size,
    );

    expect(find.text('Identity keys changed'), findsOneWidget);
    expect(find.textContaining('Bob, Carol and 1 more'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
