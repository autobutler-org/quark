import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/widgets/photos/album_actions_menu.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/tap_target_guidelines.dart' show setViewport;

/// #2267: an album's menu opens at the pointer, like every other item's, from
/// its button, a long press and a right-click alike.
void main() {
  const narrowViewport = Size(360, 640);
  const wideViewport = Size(1280, 800);
  const album = AlbumItem(id: 7, name: 'Trips');

  final rename = find.byKey(const ValueKey('album_action_rename'));
  final subAlbum = find.byKey(const ValueKey('album_action_new_sub_album'));
  final delete = find.byKey(const ValueKey('album_action_delete'));
  final export = find.byKey(const ValueKey('album_action_export'));
  final keep = find.byKey(const ValueKey('album_action_keep_on_phone'));
  final restore = find.byKey(const ValueKey('album_action_restore_to_phone'));

  /// A tile wired the way the photos page wires a user album.
  Future<void> pumpTile(
    WidgetTester tester, {
    required Size size,
    required List<String> events,
    bool canKeep = false,
    bool isKept = false,
    bool canRestore = false,
  }) async {
    setViewport(tester, size);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 260,
                child: AlbumTreeTile(
                  album: album,
                  selectedAlbumId: null,
                  expandedIds: const {},
                  onSelected: (_) => events.add('select'),
                  onToggleExpanded: (_) {},
                  onMenu: (a, position) => AlbumActionsMenu(
                    onRename: () => events.add('rename'),
                    onCreateSubAlbum: () => events.add('sub'),
                    onDelete: () => events.add('delete'),
                    onExport: () => events.add('export'),
                    onRestoreToPhone: canRestore
                        ? () => events.add('restore')
                        : null,
                    onKeepOnPhone: canKeep ? () => events.add('keep') : null,
                    isKeptOnPhone: isKept,
                  ).showAt(context, position),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  for (final size in [narrowViewport, wideViewport]) {
    final label = size == narrowViewport ? 'narrow' : 'wide';

    testWidgets('the button offers every action and runs one ($label)', (
      tester,
    ) async {
      final events = <String>[];
      await pumpTile(tester, size: size, events: events);

      await tester.tap(find.byKey(const ValueKey('album_menu_7')));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(rename, findsOneWidget);
      expect(subAlbum, findsOneWidget);
      expect(delete, findsOneWidget);
      expect(export, findsOneWidget);
      // A menu next to the album, not a sheet along the bottom edge.
      expect(find.byType(BottomSheet), findsNothing);

      await tester.tap(delete);
      await tester.pumpAndSettle();

      expect(events, ['delete']);
      expect(rename, findsNothing);
    });

    testWidgets('a right-click opens it at the pointer ($label)', (
      tester,
    ) async {
      final events = <String>[];
      await pumpTile(tester, size: size, events: events);
      final row = tester.getCenter(find.byKey(const ValueKey('album_tile_7')));

      await tester.tapAt(row, buttons: kSecondaryButton);
      await tester.pumpAndSettle();

      // Vertically at the click; a narrow screen may slide it sideways to fit.
      expect(tester.getRect(rename).top, closeTo(row.dy, 24));
      await tester.tap(rename);
      await tester.pumpAndSettle();
      expect(events, ['rename']);
    });

    testWidgets('a long press opens it too, without selecting ($label)', (
      tester,
    ) async {
      final events = <String>[];
      await pumpTile(tester, size: size, events: events);

      await tester.longPress(find.byKey(const ValueKey('album_tile_7')));
      await tester.pumpAndSettle();
      await tester.tap(subAlbum);
      await tester.pumpAndSettle();

      expect(events, ['sub']);
    });
  }

  testWidgets('Export runs the export and is left out without a handler', (
    tester,
  ) async {
    final events = <String>[];
    await pumpTile(tester, size: wideViewport, events: events);
    await tester.tap(find.byKey(const ValueKey('album_menu_7')));
    await tester.pumpAndSettle();
    await tester.tap(export);
    await tester.pumpAndSettle();
    expect(events, ['export']);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => AlbumActionsMenu(
                onRename: () {},
                onCreateSubAlbum: () {},
                onDelete: () {},
              ).showAt(context, Offset.zero),
              child: const Text('menu'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('menu'));
    await tester.pumpAndSettle();
    expect(rename, findsOneWidget);
    expect(export, findsNothing);
  });

  testWidgets('Fill automatically runs and is left out without a handler '
      '(#3568)', (tester) async {
    final autoAdd = find.byKey(const ValueKey('album_action_auto_add'));
    final events = <String>[];
    Future<void> openMenu({VoidCallback? onAutoAdd}) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => AlbumActionsMenu(
                  onRename: () {},
                  onDelete: () {},
                  onAutoAdd: onAutoAdd,
                ).showAt(context, Offset.zero),
                child: const Text('menu'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('menu'));
      await tester.pumpAndSettle();
    }

    await openMenu(onAutoAdd: () => events.add('auto-add'));
    await tester.tap(autoAdd);
    await tester.pumpAndSettle();
    expect(events, ['auto-add']);

    await openMenu();
    expect(rename, findsOneWidget);
    expect(autoAdd, findsNothing);
  });

  testWidgets('a collection trades sub-album and export for its rules '
      '(#3570)', (tester) async {
    final events = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => AlbumActionsMenu(
                onRename: () {},
                onDelete: () {},
                onEditRules: () => events.add('rules'),
                onConvert: () => events.add('convert'),
              ).showAt(context, Offset.zero),
              child: const Text('menu'),
            ),
          ),
        ),
      ),
    );
    final rules = find.byKey(const ValueKey('album_action_edit_rules'));
    final convert = find.byKey(const ValueKey('album_action_convert'));
    await tester.tap(find.text('menu'));
    await tester.pumpAndSettle();
    expect(subAlbum, findsNothing);
    expect(export, findsNothing);
    await tester.tap(rules);
    await tester.pumpAndSettle();
    await tester.tap(find.text('menu'));
    await tester.pumpAndSettle();
    await tester.tap(convert);
    await tester.pumpAndSettle();
    expect(events, ['rules', 'convert']);
  });

  group('keep on this phone (#4222)', () {
    testWidgets('the entry is left out where there is no keeping', (
      tester,
    ) async {
      await pumpTile(tester, size: narrowViewport, events: []);
      await tester.tap(find.byKey(const ValueKey('album_menu_7')));
      await tester.pumpAndSettle();

      expect(keep, findsNothing);
    });

    testWidgets('it offers to keep an album and runs the keep', (tester) async {
      final events = <String>[];
      await pumpTile(
        tester,
        size: narrowViewport,
        events: events,
        canKeep: true,
      );
      await tester.tap(find.byKey(const ValueKey('album_menu_7')));
      await tester.pumpAndSettle();

      expect(find.text('Keep on this device'), findsOneWidget);
      await tester.tap(keep);
      await tester.pumpAndSettle();
      expect(events, ['keep']);
    });

    testWidgets('a kept album offers to stop keeping it', (tester) async {
      await pumpTile(
        tester,
        size: narrowViewport,
        events: [],
        canKeep: true,
        isKept: true,
      );
      await tester.tap(find.byKey(const ValueKey('album_menu_7')));
      await tester.pumpAndSettle();

      expect(find.text('Stop keeping on this device'), findsOneWidget);
    });
  });

  group('restore to this phone (#4167)', () {
    testWidgets('the entry is left out without a handler', (tester) async {
      await pumpTile(tester, size: narrowViewport, events: []);
      await tester.tap(find.byKey(const ValueKey('album_menu_7')));
      await tester.pumpAndSettle();

      expect(restore, findsNothing);
    });

    testWidgets('it runs the restore', (tester) async {
      final events = <String>[];
      await pumpTile(
        tester,
        size: narrowViewport,
        events: events,
        canRestore: true,
      );
      await tester.tap(find.byKey(const ValueKey('album_menu_7')));
      await tester.pumpAndSettle();

      expect(find.text('Restore to this phone'), findsOneWidget);
      await tester.tap(restore);
      await tester.pumpAndSettle();
      expect(events, ['restore']);
    });
  });

  testWidgets('To-Do offers how long photos stay, and no rename, delete or '
      'convert (#978)', (tester) async {
    final events = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => AlbumActionsMenu(
                onReviewWindow: () => events.add('review'),
                onEditRules: () {},
              ).showAt(context, Offset.zero),
              child: const Text('menu'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('menu'));
    await tester.pumpAndSettle();
    for (final key in [
      'album_action_rename',
      'album_action_delete',
      'album_action_convert',
    ]) {
      expect(find.byKey(ValueKey(key)), findsNothing, reason: key);
    }
    expect(find.text('How long photos stay…'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('album_action_review_window')));
    await tester.pumpAndSettle();
    expect(events, ['review']);
  });
}
