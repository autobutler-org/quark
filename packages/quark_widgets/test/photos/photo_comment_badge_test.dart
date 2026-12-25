import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  test('label counts comments and says when some are new', () {
    expect(PhotoCommentBadge.label(1), '1 comment');
    expect(PhotoCommentBadge.label(3), '3 comments');
    expect(PhotoCommentBadge.label(3, hasNew: true), '3 comments, new');
  });

  testWidgets('renders the count with its label as a tooltip', (tester) async {
    await pumpAt(
      tester,
      const PhotoCommentBadge(count: 4, hasNew: true),
      size: narrowViewport,
    );

    expect(find.text('4'), findsOneWidget);
    final tooltip = tester.widget<Tooltip>(find.byType(Tooltip));
    expect(tooltip.message, '4 comments, new');
  });
}
