import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/widgets/file_browser/file_top_bar/file_top_bar_path_row.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../../support/file_top_bar.dart';
import '../../../support/tap_target_guidelines.dart' show setViewport;

/// #4930: a wide Files bar offers Record beside New file where the platform
/// records, and gives the chips way to the menu sooner to make room for it.
void main() {
  final record = find.byKey(const ValueKey('file_top_bar_record'));
  final newFile = find.byKey(const ValueKey('file_top_bar_new_file'));
  final roomy = Size(
    FileTopBarPathRow.collapseBreakpointFor(null, canRecord: true) + 40,
    800,
  );

  Future<void> pumpBar(
    WidgetTester tester,
    Size size, {
    VoidCallback? onRecordPressed,
  }) async {
    setViewport(tester, size);
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
        home: Scaffold(
          appBar: testFileTopBar(
            onStartSelection: () {},
            onRecordPressed: onRecordPressed,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('Record is a labeled chip with a tooltip that calls out', (
    tester,
  ) async {
    var pressed = 0;
    await pumpBar(tester, roomy, onRecordPressed: () => pressed++);

    expect(record, findsOneWidget);
    expect(
      find.descendant(of: record, matching: find.text('Record')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: record, matching: find.byIcon(QuarkIcons.mic)),
      findsOneWidget,
    );
    expect(find.byTooltip('Record a voice memo'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(record);
    expect(pressed, 1);
  });

  testWidgets('a platform that does not record has no Record', (tester) async {
    await pumpBar(tester, roomy);

    expect(newFile, findsOneWidget);
    expect(record, findsNothing);
  });

  testWidgets('with Record, the chips give way at a wider bar', (tester) async {
    // 1280 fits the chips without Record, but not with it.
    await pumpBar(tester, const Size(1280, 800), onRecordPressed: () {});

    expect(record, findsNothing);
    expect(newFile, findsNothing);
    expect(tester.takeException(), isNull);
  });
}
