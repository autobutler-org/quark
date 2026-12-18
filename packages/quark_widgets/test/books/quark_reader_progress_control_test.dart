import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The "Progress" section of the reader's Aa panel (#4851): lists every
/// [BookProgressDisplay] choice, fills the selected one, fires [onChanged],
/// and holds together at both viewports and large text scales.
void main() {
  late List<BookProgressDisplay> chosen;

  setUp(() => chosen = []);

  Widget control(BookProgressDisplay selected) => Padding(
    padding: const EdgeInsets.all(24),
    child: QuarkReaderProgressControl(
      selected: selected,
      onChanged: chosen.add,
    ),
  );

  testBothViewports('renders every choice and calls back on tap', (
    tester,
    size,
  ) async {
    await pumpAt(tester, control(BookProgressDisplay.page), size: size);
    expect(find.text('Progress'), findsOneWidget);
    for (final choice in BookProgressDisplay.values) {
      final button = find.byKey(ValueKey('reader_progress_${choice.name}'));
      expect(button, findsOneWidget);
      await tester.tap(button);
    }
    expect(chosen, BookProgressDisplay.values);
    expect(tester.takeException(), isNull);
  });

  testWidgets('fills only the selected choice', (tester) async {
    await pumpAt(tester, control(BookProgressDisplay.clock));
    for (final choice in BookProgressDisplay.values) {
      final widget = tester.widget(
        find.byKey(ValueKey('reader_progress_${choice.name}')),
      );
      expect(
        widget,
        choice == BookProgressDisplay.clock
            ? isA<FilledButton>()
            : isA<OutlinedButton>(),
        reason: choice.name,
      );
    }
  });

  testBothViewports('meets tap target guidelines', (tester, size) async {
    await pumpAt(tester, control(BookProgressDisplay.none), size: size);
    await expectTapTargetGuidelines(tester);
  });

  testTextScales('holds together at large text scales', (tester, size) async {
    await pumpAt(
      tester,
      SingleChildScrollView(child: control(BookProgressDisplay.bookTimeLeft)),
      size: size,
    );
    await expectHoldsTogether(tester, size);
  });
}
