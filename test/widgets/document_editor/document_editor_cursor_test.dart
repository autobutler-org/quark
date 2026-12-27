import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/document_editor/document_editor_toolbar.dart';
import 'package:quark/widgets/document_editor/document_page_frame.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/tap_target_guidelines.dart' show setViewport;

// flutter_quill draws its controls with package:flutter/material, which Quark's
// theme does not reach, so the desktop apps showed the arrow over them (#5717).
void main() {
  late QuillController controller;
  late FocusNode focus;
  late ScrollController scroll;

  setUp(() {
    controller = QuillController.basic();
    focus = FocusNode();
    scroll = ScrollController();
  });

  tearDown(() {
    controller.dispose();
    focus.dispose();
    scroll.dispose();
  });

  Future<void> pump(WidgetTester tester, Widget body) async {
    // Wide enough that no toolbar button is scrolled away.
    setViewport(tester, const Size(1600, 900));
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        localizationsDelegates: const [FlutterQuillLocalizations.delegate],
        home: Scaffold(body: body),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<MouseCursor?> cursorAt(WidgetTester tester, Offset position) async {
    tester.binding.handlePointerEvent(
      PointerHoverEvent(
        kind: PointerDeviceKind.mouse,
        device: 1,
        position: position,
      ),
    );
    await tester.pump();
    return RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1);
  }

  Widget toolbar() => Column(
    children: [
      DocumentEditorToolbar(
        controller: controller,
        onPickBackgroundColor: (_, _) async {},
      ),
    ],
  );

  Widget page({required bool isReadOnly}) {
    controller
      ..formatText(0, 0, Attribute.unchecked)
      ..readOnly = isReadOnly;
    return DocumentPageFrame(
      controller: controller,
      editorFocus: focus,
      scrollController: scroll,
      darkPage: false,
      themeColor: QuarkThemeColor.classic,
      isReadOnly: isReadOnly,
      onTap: () {},
      onKeyPressed: (_, _) => null,
    );
  }

  final desktop = TargetPlatformVariant.desktop();
  // The box itself: its line's leading slot is wider.
  final box = find.descendant(
    of: find.byType(QuillCheckboxPoint),
    matching: find.byWidgetPredicate((w) => '${w.runtimeType}' == 'InkWell'),
  );

  testWidgets('a toolbar button shows the hand', (tester) async {
    await pump(tester, toolbar());
    final button = find.byKey(
      const ValueKey('document_editor_indent_increase'),
    );
    expect(
      await cursorAt(tester, tester.getCenter(button)),
      SystemMouseCursors.click,
    );
  }, variant: desktop);

  testWidgets('a toolbar button with nothing to undo does not', (tester) async {
    await pump(tester, toolbar());
    final undo = find.byType(QuillToolbarHistoryButton).first;
    expect(
      await cursorAt(tester, tester.getCenter(undo)),
      isNot(SystemMouseCursors.click),
    );
  }, variant: desktop);

  testWidgets('a heading menu row shows the hand', (tester) async {
    await pump(tester, toolbar());
    await tester.tap(find.byType(QuillToolbarSelectHeaderStyleDropdownButton));
    await tester.pumpAndSettle();
    expect(
      await cursorAt(tester, tester.getCenter(find.text('Heading 2'))),
      SystemMouseCursors.click,
    );
  }, variant: desktop);

  testWidgets('a checklist box shows the hand and still ticks', (tester) async {
    await pump(tester, page(isReadOnly: false));
    expect(
      await cursorAt(tester, tester.getCenter(box)),
      SystemMouseCursors.click,
    );
    await tester.tap(box);
    await tester.pumpAndSettle();
    expect(controller.document.toDelta().toJson().single['attributes'], {
      'list': 'checked',
    });
  }, variant: desktop);

  testWidgets('a checklist box does not show the hand in a document open for '
      'reading', (tester) async {
    await pump(tester, page(isReadOnly: true));
    expect(
      await cursorAt(tester, tester.getCenter(box)),
      isNot(SystemMouseCursors.click),
    );
  }, variant: desktop);
}
