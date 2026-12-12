import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/widgets/photos/photos_bar_bottom.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/tap_target_guidelines.dart';

/// #2576: Duplicates is a labeled control on the Photos bar at every width —
/// a chip reading "Duplicates" on a wide screen, a labeled menu on a phone —
/// never an icon whose only name is a hover tooltip.
void main() {
  Future<List<String>> pump(
    WidgetTester tester,
    Size size, {
    double textScale = 1,
    bool phoneTools = false,
    bool slideshow = false,
    bool locations = false,
  }) async {
    final taps = <String>[];
    setViewport(tester, size);
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: MediaQuery(
          data: MediaQueryData(
            size: size,
            textScaler: TextScaler.linear(textScale),
          ),
          child: Scaffold(
            appBar: QuarkAppBar(
              label: 'Photos',
              icon: Icons.photo,
              bottom: PhotosBarBottom(
                title: 'Library',
                onDuplicates: () => taps.add('duplicates'),
                onBackup: () => taps.add('backup'),
                onStorage: () => taps.add('storage'),
                onExport: () => taps.add('export'),
                onTrash: () => taps.add('trash'),
                onSlideshow: slideshow ? () => taps.add('slideshow') : null,
                onLocations: locations ? () => taps.add('locations') : null,
                onPickLibrary: phoneTools ? () => taps.add('picker') : null,
                onGridSize: phoneTools ? () => taps.add('grid size') : null,
              ),
            ),
          ),
        ),
      ),
    );
    return taps;
  }

  testWidgets('a wide screen shows a Duplicates chip with its word', (
    tester,
  ) async {
    final taps = await pump(tester, wideViewport);

    final chip = find.byKey(const ValueKey('photos_duplicates'));
    expect(
      find.descendant(of: chip, matching: find.text('Duplicates')),
      findsOneWidget,
    );
    expect(find.text('Library'), findsOneWidget);
    await expectTapTargetGuidelines(tester);

    await tester.tap(chip);
    expect(taps, ['duplicates']);
  });

  testWidgets('a phone folds Duplicates into a labeled menu', (tester) async {
    final taps = await pump(tester, narrowViewport);

    expect(find.byKey(const ValueKey('photos_duplicates')), findsNothing);
    final menu = find.byKey(const ValueKey('app_bar_bottom_menu'));
    expect(
      find.descendant(of: menu, matching: find.text('Tools')),
      findsOneWidget,
    );
    await expectTapTargetGuidelines(tester);

    await tester.tap(menu);
    await tester.pumpAndSettle();
    final item = find.byKey(const ValueKey('photos_menu_duplicates'));
    expect(
      find.descendant(of: item, matching: find.text('Duplicates')),
      findsOneWidget,
    );
    await expectTapTargetGuidelines(tester);

    await tester.tap(item);
    await tester.pumpAndSettle();
    expect(taps, ['duplicates']);
  });

  // #3569: the backup check is a labeled control at every width too.
  testWidgets('Backup is a chip on a wide screen and a menu item on a phone', (
    tester,
  ) async {
    var taps = await pump(tester, wideViewport);
    final chip = find.byKey(const ValueKey('photos_backup'));
    expect(
      find.descendant(of: chip, matching: find.text('Backup')),
      findsOneWidget,
    );
    await expectTapTargetGuidelines(tester);
    await tester.tap(chip);
    expect(taps, ['backup']);

    taps = await pump(tester, narrowViewport);
    expect(chip, findsNothing);
    await tester.tap(find.byKey(const ValueKey('app_bar_bottom_menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('photos_menu_backup')));
    await tester.pumpAndSettle();
    expect(taps, ['backup']);
  });

  // #3557: Locations is a labeled control at every width, and is left out
  // when the page passes nothing, as while the photo map is off (#4277).
  testWidgets('Locations is a chip wide and a Tools item on a phone', (
    tester,
  ) async {
    final chip = find.byKey(const ValueKey('photos_locations'));
    await pump(tester, wideViewport);
    expect(chip, findsNothing);

    var taps = await pump(tester, wideViewport, locations: true);
    expect(
      find.descendant(of: chip, matching: find.text('Locations')),
      findsOneWidget,
    );
    await tester.tap(chip);
    expect(taps, ['locations']);

    taps = await pump(tester, narrowViewport, locations: true);
    expect(chip, findsNothing);
    await tester.tap(find.byKey(const ValueKey('app_bar_bottom_menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('photos_menu_locations')));
    await tester.pumpAndSettle();
    expect(taps, ['locations']);
    expect(tester.takeException(), isNull);
  });

  for (final size in const [narrowViewport, wideViewport]) {
    testWidgets('lays out at 2.0 text scale at $size', (tester) async {
      await pump(tester, size, textScale: 2);

      expect(tester.takeException(), isNull);
      expect(
        find.text(size == narrowViewport ? 'Tools' : 'Duplicates'),
        findsOneWidget,
      );
    });
  }

  // #4149: a phone has no sidebar, so the title opens the library picker and
  // the grid size joins the tools.
  testWidgets('a phone title is a picker chip, and Tools holds Grid size', (
    tester,
  ) async {
    final taps = await pump(tester, narrowViewport, phoneTools: true);

    final picker = find.byKey(const ValueKey('photos_library_picker'));
    expect(
      find.descendant(of: picker, matching: find.text('Library')),
      findsOneWidget,
    );
    await expectTapTargetGuidelines(tester);
    await tester.tap(picker);

    await tester.tap(find.byKey(const ValueKey('app_bar_bottom_menu')));
    await tester.pumpAndSettle();
    final item = find.byKey(const ValueKey('photos_menu_grid_size'));
    expect(
      find.descendant(of: item, matching: find.text('Grid size')),
      findsOneWidget,
    );
    await tester.tap(item);
    await tester.pumpAndSettle();

    expect(taps, ['picker', 'grid size']);
  });

  testWidgets('without the phone tools the title is plain text', (
    tester,
  ) async {
    await pump(tester, narrowViewport);

    expect(find.byKey(const ValueKey('photos_library_picker')), findsNothing);
    expect(find.text('Library'), findsOneWidget);
  });

  testWidgets('Export is a labeled chip wide and a menu item on a phone', (
    tester,
  ) async {
    var taps = await pump(tester, wideViewport);
    final chip = find.byKey(const ValueKey('photos_export'));
    expect(
      find.descendant(of: chip, matching: find.text('Export')),
      findsOneWidget,
    );
    await tester.tap(chip);
    expect(taps, ['export']);

    taps = await pump(tester, narrowViewport);
    expect(chip, findsNothing);
    await tester.tap(find.byKey(const ValueKey('app_bar_bottom_menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('photos_menu_export')));
    await tester.pumpAndSettle();
    expect(taps, ['export']);
  });

  testWidgets('Slideshow is a labeled chip wide and a Tools item on a phone '
      '(#4179)', (tester) async {
    var taps = await pump(tester, wideViewport, slideshow: true);
    final chip = find.byKey(const ValueKey('photos_slideshow'));
    expect(
      find.descendant(of: chip, matching: find.text('Slideshow')),
      findsOneWidget,
    );
    await tester.tap(chip);
    expect(taps, ['slideshow']);

    taps = await pump(tester, narrowViewport, slideshow: true);
    expect(chip, findsNothing);
    await tester.tap(find.byKey(const ValueKey('app_bar_bottom_menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('photos_menu_slideshow')));
    await tester.pumpAndSettle();
    expect(taps, ['slideshow']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Storage is a labeled chip wide and a menu item on a phone', (
    tester,
  ) async {
    var taps = await pump(tester, wideViewport);
    final chip = find.byKey(const ValueKey('photos_storage'));
    expect(
      find.descendant(of: chip, matching: find.text('Storage')),
      findsOneWidget,
    );
    await tester.tap(chip);
    expect(taps, ['storage']);

    taps = await pump(tester, narrowViewport);
    await tester.tap(find.byKey(const ValueKey('app_bar_bottom_menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('photos_menu_storage')));
    await tester.pumpAndSettle();
    expect(taps, ['storage']);
  });

  // #4153: the drawer has no Trash row, so Photos leads there at every width.
  testWidgets('Trash is a labeled chip wide and a Tools item on a phone', (
    tester,
  ) async {
    var taps = await pump(tester, wideViewport);
    final chip = find.byKey(const ValueKey('photos_trash'));
    expect(
      find.descendant(of: chip, matching: find.text('Trash')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.tap(chip);
    expect(taps, ['trash']);

    taps = await pump(tester, narrowViewport);
    expect(chip, findsNothing);
    await tester.tap(find.byKey(const ValueKey('app_bar_bottom_menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('photos_menu_trash')));
    await tester.pumpAndSettle();
    expect(taps, ['trash']);
  });
}
