import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Read-only workbook surface (#3272): lazy sheet building for the selected
/// tab, switching tabs through [SheetTabStrip.readOnly], and loading, error,
/// and empty states across narrow and wide viewports.
void main() {
  const tabs = ['Budget', 'Expenses', 'Notes'];

  testBothViewports('builds only the active sheet and switches tabs', (
    tester,
    size,
  ) async {
    final built = <int>[];
    final selected = <int>[];
    var current = 0;

    await pumpAt(
      tester,
      StatefulBuilder(
        builder: (context, setState) => QuarkWorkbookView(
          tabNames: tabs,
          selectedIndex: current,
          onSelectTab: (index) {
            selected.add(index);
            setState(() => current = index);
          },
          sheetBuilder: (context, index) {
            built.add(index);
            return Center(child: Text('Grid for ${tabs[index]}'));
          },
        ),
      ),
      size: size,
    );

    expect(find.byKey(const ValueKey('workbook_sheet_stage')), findsOneWidget);
    expect(find.text('Grid for Budget'), findsOneWidget);
    expect(find.text('Grid for Expenses'), findsNothing);
    expect(built, [0]);
    expect(find.byKey(const ValueKey('sheet_tab_add')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('sheet_tab_1')));
    await tester.pumpAndSettle();

    expect(selected, [1]);
    expect(built, [0, 1]);
    expect(find.text('Grid for Expenses'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('shows loader while loading', (tester, size) async {
    await pumpAt(
      tester,
      QuarkWorkbookView(
        tabNames: const [],
        selectedIndex: 0,
        isLoading: true,
        sheetBuilder: (_, _) => const SizedBox.shrink(),
      ),
      size: size,
    );

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.byKey(const ValueKey('workbook_sheet_stage')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('shows error state and invokes onRetry', (
    tester,
    size,
  ) async {
    var retries = 0;
    await pumpAt(
      tester,
      QuarkWorkbookView(
        tabNames: const [],
        selectedIndex: 0,
        error: "Couldn't open the spreadsheet.",
        onRetry: () => retries++,
        sheetBuilder: (_, _) => const SizedBox.shrink(),
      ),
      size: size,
    );

    expect(find.text("Couldn't open this spreadsheet"), findsOneWidget);
    expect(find.text("Couldn't open the spreadsheet."), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('workbook_view_retry')));
    await tester.pump();
    expect(retries, 1);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('hides retry button when onRetry is null', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      QuarkWorkbookView(
        tabNames: const [],
        selectedIndex: 0,
        error: "Couldn't open the spreadsheet.",
        sheetBuilder: (_, _) => const SizedBox.shrink(),
      ),
      size: size,
    );

    expect(find.byKey(const ValueKey('workbook_view_retry')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('shows empty state when workbook has no sheets', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      QuarkWorkbookView(
        tabNames: const [],
        selectedIndex: 0,
        sheetBuilder: (_, _) => const SizedBox.shrink(),
      ),
      size: size,
    );

    expect(find.text('This spreadsheet is empty'), findsOneWidget);
    expect(find.text('There are no sheets to show.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testLargeText('fits tabs and retry button at large text scale', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      QuarkWorkbookView(
        tabNames: tabs,
        selectedIndex: 0,
        onSelectTab: (_) {},
        sheetBuilder: (_, index) => Center(child: Text(tabs[index])),
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expectNoClippedText(tester);
    await expectTapTargetGuidelines(tester);
  });
}
