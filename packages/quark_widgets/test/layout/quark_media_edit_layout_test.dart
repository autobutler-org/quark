import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// A photo or video editor gives its picture every pixel its controls do
/// not need, and never lets the controls take more than their share.
void main() {
  Finder key(String k) => find.byKey(ValueKey(k));

  Widget layout({
    required double controlsHeight,
    Widget? header,
    Widget? toolBar,
  }) => QuarkMediaEditLayout(
    header: header,
    toolBar: toolBar,
    canvas: const SizedBox.expand(key: ValueKey('canvas')),
    controls: SizedBox(
      key: const ValueKey('controls'),
      height: controlsHeight,
      child: const ColoredBox(color: Color(0xFF336699)),
    ),
    finishBar: const SizedBox(key: ValueKey('finish'), height: 56),
  );

  testBothViewports('short controls take their own height and the picture '
      'takes the rest', (tester, size) async {
    await pumpAt(tester, layout(controlsHeight: 120), size: size);

    expect(tester.takeException(), isNull);
    expect(tester.getSize(key('media_edit_layout_controls')).height, 120);
    expect(tester.getSize(key('canvas')).height, size.height - 120 - 56);
    expect(tester.getRect(key('finish')).bottom, size.height);
  });

  testBothViewports('tall controls stop at their share and scroll', (
    tester,
    size,
  ) async {
    await pumpAt(tester, layout(controlsHeight: 2000), size: size);

    expect(tester.takeException(), isNull);
    final share = size.height * QuarkMediaEditLayout.maxControlsShare;
    expect(
      tester.getSize(key('media_edit_layout_controls')).height,
      closeTo(share, 0.01),
    );
    expect(
      tester.getSize(key('canvas')).height,
      closeTo(size.height - share - 56, 0.01),
    );

    await tester.drag(key('media_edit_layout_controls'), const Offset(0, -300));
    await tester.pump();
    expect(
      tester.getRect(key('controls')).top,
      lessThan(tester.getRect(key('media_edit_layout_controls')).top),
    );
  });

  testWidgets('a header sits above the picture', (tester) async {
    await pumpAt(
      tester,
      layout(
        controlsHeight: 120,
        header: const SizedBox(key: ValueKey('header'), height: 40),
      ),
      size: narrowViewport,
    );

    expect(tester.getRect(key('header')).top, 0);
    expect(tester.getRect(key('canvas')).top, 40);
  });

  testBothViewports('a tool bar sits under the picture and stays put while '
      'the controls scroll', (tester, size) async {
    await pumpAt(
      tester,
      layout(
        controlsHeight: 2000,
        toolBar: const SizedBox(key: ValueKey('tool_bar'), height: 48),
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    final bar = tester.getRect(key('tool_bar'));
    expect(bar.top, tester.getRect(key('canvas')).bottom);
    expect(bar.bottom, tester.getRect(key('media_edit_layout_controls')).top);

    await tester.drag(key('media_edit_layout_controls'), const Offset(0, -300));
    await tester.pump();
    expect(tester.getRect(key('tool_bar')), bar);
  });
}
