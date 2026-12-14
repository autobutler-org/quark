import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// #4230: a phone editor shows its page as wide as the screen, with a strip
/// under it and a toolbar along the bottom; a wide window keeps its own
/// layout.
void main() {
  Finder key(String k) => find.byKey(ValueKey(k));

  late EdgeInsets stagePadding;

  Widget layout({Widget? header}) => QuarkEditorLayout(
    aspectRatio: 16 / 9,
    wide: const SizedBox.expand(key: ValueKey('wide')),
    header: header,
    stageBuilder: (context, padding) {
      stagePadding = padding;
      return const ColoredBox(color: Color(0xFF000000));
    },
    strip: const SizedBox(key: ValueKey('strip'), height: 70),
    toolbar: const SizedBox(key: ValueKey('toolbar'), height: 56),
  );

  testBothViewports('a phone stacks the page, the strip and the toolbar; a '
      'wide window shows its own layout', (tester, size) async {
    await pumpAt(tester, layout(), size: size);
    expect(tester.takeException(), isNull);
    if (size == wideViewport) {
      expect(key('wide'), findsOneWidget);
      expect(key('editor_layout_stage'), findsNothing);
      expect(key('strip'), findsNothing);
      return;
    }
    expect(key('wide'), findsNothing);
    const inset = QuarkEditorLayout.stageInset;
    expect(stagePadding, const EdgeInsets.all(inset));
    final stage = tester.getRect(key('editor_layout_stage'));
    expect(stage.width, size.width);
    // The page inside the padding is the screen's width less the inset on
    // each side, at the aspect ratio.
    expect(stage.height, (size.width - 2 * inset) * 9 / 16 + 2 * inset);
    expect(tester.getRect(key('strip')).top, stage.bottom);
    expect(tester.getRect(key('toolbar')).bottom, size.height);
  });

  testWidgets('a header goes above the page', (tester) async {
    await pumpAt(
      tester,
      layout(header: const SizedBox(key: ValueKey('header'), height: 30)),
      size: narrowViewport,
    );
    expect(tester.getRect(key('header')).top, 0);
    expect(tester.getRect(key('editor_layout_stage')).top, 30);
  });

  testWidgets('a short screen shrinks the page before the strip and the '
      'toolbar', (tester) async {
    await pumpAt(tester, layout(), size: const Size(360, 220));
    expect(tester.takeException(), isNull);
    expect(tester.getRect(key('editor_layout_stage')).height, 220 - 70 - 56);
    expect(tester.getRect(key('toolbar')).bottom, 220);
  });
}
