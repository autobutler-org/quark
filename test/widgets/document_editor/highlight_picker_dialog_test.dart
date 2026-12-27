import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/document_editor/highlight_picker_dialog.dart';

/// The swatches were unnamed circles, so a screen reader had nothing to say
/// and a keyboard couldn't reach them.
void main() {
  testWidgets('every swatch is a named button that picks its color', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    Color? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => picked = await showDialog<Color?>(
              context: context,
              builder: (_) => const HighlightPickerDialog(),
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.byType(IconButton), findsNWidgets(8));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));

    await tester.tap(find.byTooltip('Pink'));
    await tester.pumpAndSettle();
    expect(picked, const Color(0xFFF48FB1));
    semantics.dispose();
  });
}
