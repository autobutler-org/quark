import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/widgets/photos/photo_sort_button.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// #4184: the sort menu turns folding bursts and RAW+JPEG pairs on and off.
void main() {
  Future<void> pumpButton(
    WidgetTester tester, {
    required bool stacking,
    ValueChanged<bool>? onStackingChanged,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        home: Scaffold(
          body: Center(
            child: PhotoSortButton(
              sortField: PhotoSortField.taken,
              sortOrder: PhotoSortOrder.desc,
              onChanged: (_, _) {},
              stacking: stacking,
              onStackingChanged: onStackingChanged,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('photos_sort')));
    await tester.pumpAndSettle();
  }

  final row = find.byKey(const ValueKey('photos_sort_stacks'));

  testWidgets('checks the row while stacking and switches it off', (
    tester,
  ) async {
    final changes = <bool>[];
    await pumpButton(tester, stacking: true, onStackingChanged: changes.add);

    expect(
      find.descendant(of: row, matching: find.byIcon(QuarkIcons.check)),
      findsOneWidget,
    );
    await tester.tap(row);
    await tester.pumpAndSettle();

    expect(changes, [false]);
  });

  testWidgets('switches it back on', (tester) async {
    final changes = <bool>[];
    await pumpButton(tester, stacking: false, onStackingChanged: changes.add);

    expect(
      find.descendant(of: row, matching: find.byIcon(QuarkIcons.check)),
      findsNothing,
    );
    await tester.tap(row);
    await tester.pumpAndSettle();

    expect(changes, [true]);
  });

  testWidgets('leaves the row out without onStackingChanged', (tester) async {
    await pumpButton(tester, stacking: true);

    expect(row, findsNothing);
  });
}
