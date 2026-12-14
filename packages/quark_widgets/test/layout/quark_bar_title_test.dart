import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  Widget inBar(Widget title) => Scaffold(
    appBar: AppBar(title: title, actions: const [SizedBox(width: 96)]),
  );

  testBothViewports('a long title is cut short above its status', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      inBar(
        QuarkBarTitle(
          title: 'A very long document name ' * 6,
          status: 'Saved',
          tooltip: 'Rename',
          onTap: () {},
        ),
      ),
      size: size,
      scaffold: false,
    );
    expect(find.byKey(const ValueKey('bar_title_status')), findsOneWidget);
    expect(find.text('Saved'), findsOneWidget);
    expect(
      tester.getRect(find.text('Saved')).top,
      greaterThan(tester.getRect(find.textContaining('A very long')).top),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('a tap reaches onTap', (tester) async {
    var taps = 0;
    await pumpAt(
      tester,
      inBar(
        QuarkBarTitle(
          key: const ValueKey('title'),
          title: 'Notes',
          status: 'Read-only',
          onTap: () => taps++,
        ),
      ),
      scaffold: false,
    );
    await tester.tap(find.byKey(const ValueKey('title')));
    expect(taps, 1);
  });

  testWidgets('no status leaves the title on its own, not tappable', (
    tester,
  ) async {
    await pumpAt(
      tester,
      inBar(const QuarkBarTitle(title: 'Notes')),
      scaffold: false,
    );
    expect(find.byKey(const ValueKey('bar_title_status')), findsNothing);
    expect(find.byType(InkWell), findsNothing);
  });
}
