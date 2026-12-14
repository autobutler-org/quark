import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// #4230: a document editor's page bar shows the wide window's actions and second
/// row, and on a phone two actions and a subtitle under the title instead.
void main() {
  Finder key(String k) => find.byKey(ValueKey(k));

  var backs = 0;
  setUp(() => backs = 0);

  Widget page() => QuarkEditorScaffold(
    title: 'Quarterly review',
    subtitle: 'Slide 1 of 4 · Saved',
    onBack: () => backs++,
    actions: [
      for (final k in ['undo', 'redo', 'export'])
        QuarkBarIconButton(
          key: ValueKey(k),
          icon: QuarkIcons.undo,
          tooltip: k,
          onPressed: () {},
        ),
    ],
    compactActions: [
      QuarkBarChip(
        key: const ValueKey('present'),
        icon: QuarkIcons.play_arrow,
        label: 'Present',
        onPressed: () {},
      ),
      QuarkBarIconButton(
        key: const ValueKey('more'),
        icon: QuarkIcons.more_vert,
        tooltip: 'More',
        onPressed: () {},
      ),
    ],
    bottom: const PreferredSize(
      preferredSize: Size.fromHeight(48),
      child: SizedBox(key: ValueKey('bottom'), height: 48),
    ),
    body: const SizedBox.expand(key: ValueKey('body')),
  );

  testBothViewports('a phone shows two actions and the subtitle in one row; '
      'a wide window its actions and second row', (tester, size) async {
    await pumpAt(tester, page(), size: size, scaffold: false);
    expect(tester.takeException(), isNull);
    expect(key('editor_bar_title'), findsOneWidget);
    final phone = size == narrowViewport;
    for (final k in ['present', 'more']) {
      expect(key(k), phone ? findsOneWidget : findsNothing, reason: k);
    }
    for (final k in ['undo', 'redo', 'export', 'bottom']) {
      expect(key(k), phone ? findsNothing : findsOneWidget, reason: k);
    }
    expect(key('editor_bar_subtitle'), phone ? findsOneWidget : findsNothing);
    // A phone's body starts right under the one-row bar.
    expect(
      tester.getRect(key('body')).top,
      phone ? kToolbarHeight : kToolbarHeight + 48,
    );
  });

  testWidgets('the back arrow leaves', (tester) async {
    await pumpAt(tester, page(), size: narrowViewport, scaffold: false);
    await tester.tap(find.byType(BackButton));
    expect(backs, 1);
  });

  testWidgets('a long title keeps to one line beside the actions', (
    tester,
  ) async {
    await pumpAt(
      tester,
      QuarkEditorScaffold(
        title: 'A presentation with a very long name that cannot fit',
        subtitle: 'Slide 12 of 40 · Saving…',
        onBack: () {},
        compactActions: [
          QuarkBarIconButton(
            icon: QuarkIcons.more_vert,
            tooltip: 'More',
            onPressed: () {},
          ),
        ],
        body: const SizedBox.expand(),
      ),
      size: narrowViewport,
      scaffold: false,
    );
    expect(tester.takeException(), isNull);
    expect(
      tester.widget<Text>(key('editor_bar_title')).overflow,
      TextOverflow.ellipsis,
    );
  });
}
