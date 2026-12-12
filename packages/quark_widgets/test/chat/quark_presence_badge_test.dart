import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// `find.byTooltip` only sees `package:flutter/material`'s Tooltip, and the
/// presence badge's is `material_ui`'s, so match it by its message.
Finder _tooltip(String message) => find.byWidgetPredicate(
  (widget) => widget is Tooltip && widget.message == message,
);

/// The online dot (#4636): a token-colored dot over its child, never the
/// only signal, since it carries the tooltip and label "Online".
void main() {
  testBothViewports('draws a token-colored dot labeled Online', (
    tester,
    size,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpAt(
      tester,
      const Center(
        child: QuarkPresenceBadge(child: SizedBox.square(dimension: 28)),
      ),
      size: size,
    );

    expect(_tooltip(QuarkPresenceBadge.label), findsOneWidget);
    expect(find.bySemanticsLabel('Online'), findsOneWidget);
    final context = tester.element(find.byType(QuarkPresenceBadge));
    final dot = tester.widget<Container>(
      find.descendant(
        of: find.byType(QuarkPresenceBadge),
        matching: find.byType(Container),
      ),
    );
    expect(
      (dot.decoration! as BoxDecoration).color,
      QuarkTokens.of(context).success,
    );
    expect(tester.takeException(), isNull);
    handle.dispose();
  });
}
