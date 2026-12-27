import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/widgets/doc_sheet_tile.dart';
import 'package:quark_icons/quark_icons.dart';

/// #2276: a right-click on a Docs or Sheets row opens the menu its three-dot
/// button does.
void main() {
  const path = 'reports/budget.qsheet';
  final rename = find.byKey(const ValueKey('doc_sheet_rename_$path'));

  Future<void> pumpTile(
    WidgetTester tester, {
    VoidCallback? onRename,
    VoidCallback? onShare,
    VoidCallback? onDelete,
  }) => tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: DocSheetTile(
          relPath: path,
          deviceName: 'Data',
          showDevice: false,
          onTap: () {},
          onRename: onRename,
          onShare: onShare,
          onDelete: onDelete,
        ),
      ),
    ),
  );

  testWidgets('a right-click opens Rename, like the button', (tester) async {
    var renamed = 0;
    await pumpTile(tester, onRename: () => renamed++);

    await tester.tap(find.byKey(const ValueKey('doc_sheet_menu_$path')));
    await tester.pumpAndSettle();
    expect(rename, findsOneWidget);
    await tester.tapAt(const Offset(5, 500));
    await tester.pumpAndSettle();

    await tester.tapAt(
      tester.getCenter(find.byType(ListTile)),
      buttons: kSecondaryButton,
    );
    await tester.pumpAndSettle();
    await tester.tap(rename);
    await tester.pumpAndSettle();

    expect(renamed, 1);
  });

  testWidgets('Delete is in the row menu when the row can be deleted', (
    tester,
  ) async {
    var deleted = 0;
    await pumpTile(tester, onRename: () {}, onDelete: () => deleted++);
    await tester.tap(find.byKey(const ValueKey('doc_sheet_menu_$path')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('doc_sheet_delete_$path')));
    await tester.pumpAndSettle();
    expect(deleted, 1);
  });

  testWidgets('Share is in the row menu when the row can be shared', (
    tester,
  ) async {
    var shared = 0;
    await pumpTile(tester, onShare: () => shared++);
    await tester.tap(find.byKey(const ValueKey('doc_sheet_menu_$path')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('doc_sheet_share_$path')));
    await tester.pumpAndSettle();
    expect(shared, 1);
  });

  testWidgets('a row with no actions opens nothing', (tester) async {
    await pumpTile(tester);

    await tester.tapAt(
      tester.getCenter(find.byType(ListTile)),
      buttons: kSecondaryButton,
    );
    await tester.pumpAndSettle();

    expect(find.byType(PopupMenuItem<int>), findsNothing);
  });

  testWidgets('a presentation gets its own icon and loses its extension', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DocSheetTile(
            relPath: 'talks/Pitch.qslide',
            deviceName: '',
            showDevice: false,
            onTap: () {},
          ),
        ),
      ),
    );

    expect(find.text('Pitch'), findsOneWidget);
    expect(find.byIcon(QuarkIcons.slideshow_outlined), findsOneWidget);
    expect(DocSheetTile.isSlides('a/B.QSLIDE'), isTrue);
    expect(DocSheetTile.isSheet('a/B.qslide'), isFalse);
  });

  group('the subtitle says where and when (#4227)', () {
    Future<void> pumpDated(
      WidgetTester tester, {
      required String relPath,
      DateTime? modifiedAt,
    }) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DocSheetTile(
            relPath: relPath,
            deviceName: '',
            showDevice: false,
            modifiedAt: modifiedAt,
            onTap: () {},
          ),
        ),
      ),
    );

    testWidgets('folder, then the date', (tester) async {
      await pumpDated(
        tester,
        relPath: 'Documents/Notes.qdoc',
        modifiedAt: DateTime.now().subtract(const Duration(days: 1)),
      );
      expect(find.text('Documents · Yesterday'), findsOneWidget);
    });

    testWidgets('a file at the top level shows only the date', (tester) async {
      await pumpDated(
        tester,
        relPath: 'Notes.qdoc',
        modifiedAt: DateTime.now(),
      );
      expect(find.text('Today'), findsOneWidget);
    });

    testWidgets('no date from the Quark leaves the folder alone', (
      tester,
    ) async {
      await pumpDated(tester, relPath: 'Documents/Notes.qdoc');
      expect(find.text('Documents'), findsOneWidget);
    });
  });

  // #5731: a phone has no right-click.
  testWidgets('a long press opens the menu', (tester) async {
    await pumpTile(tester, onRename: () {});
    await tester.longPress(find.byType(ListTile));
    await tester.pumpAndSettle();
    expect(rename, findsOneWidget);
  });
}
