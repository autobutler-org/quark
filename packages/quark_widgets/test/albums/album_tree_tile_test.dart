import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _tree = AlbumItem(
  id: 1,
  name: 'Trips',
  itemCount: 12,
  children: [
    AlbumItem(id: 2, name: 'Iceland', itemCount: 40),
    AlbumItem(id: 3, name: 'Japan'),
  ],
);

void main() {
  Future<void> pumpTile(
    WidgetTester tester, {
    Size size = wideViewport,
    AlbumItem album = _tree,
    int? selectedAlbumId,
    Set<int> expandedIds = const {},
    List<String>? events,
    bool withMenu = false,
    IconData? systemIcon,
    List<Offset>? positions,
    bool withCovers = false,
  }) {
    void record(String e) => events?.add(e);
    return pumpAt(
      tester,
      Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 240,
          child: AlbumTreeTile(
            album: album,
            selectedAlbumId: selectedAlbumId,
            expandedIds: expandedIds,
            systemIcon: systemIcon,
            coverBuilder: withCovers
                ? (context, album) => ColoredBox(
                    key: ValueKey('picture_${album.id}'),
                    color: Colors.teal,
                  )
                : null,
            onSelected: (a) => record('select:${a.id}'),
            onToggleExpanded: (id) => record('toggle:$id'),
            onMenu: withMenu
                ? (a, position) {
                    record('menu:${a.id}');
                    positions?.add(position);
                  }
                : null,
          ),
        ),
      ),
      size: size,
    );
  }

  testWidgets('shows the name and the item count', (tester) async {
    await pumpTile(tester);

    expect(find.text('Trips'), findsOneWidget);
    expect(find.text('12'), findsOneWidget);
  });

  testWidgets('hides the count for an empty album', (tester) async {
    await pumpTile(
      tester,
      size: narrowViewport,
      album: const AlbumItem(id: 9, name: 'Empty'),
    );

    expect(find.text('0'), findsNothing);
  });

  testWidgets('keeps children hidden until the id is expanded', (tester) async {
    await pumpTile(tester);

    expect(find.text('Iceland'), findsNothing);
    expect(find.byIcon(QuarkIcons.chevron_right), findsOneWidget);
  });

  testBothViewports('renders the children of an expanded album, each level '
      'indented further than the last', (tester, size) async {
    await pumpTile(tester, size: size, expandedIds: const {1});

    expect(find.text('Iceland'), findsOneWidget);
    expect(find.text('Japan'), findsOneWidget);
    expect(find.byIcon(QuarkIcons.expand_more), findsOneWidget);
    expect(
      tester.getRect(find.text('Iceland')).left,
      greaterThan(tester.getRect(find.text('Trips')).left),
    );
  });

  testWidgets('reports the album that was tapped, at any depth', (
    tester,
  ) async {
    final events = <String>[];
    await pumpTile(tester, expandedIds: const {1}, events: events);

    await tester.tap(find.byKey(const ValueKey('album_tile_1')));
    await tester.tap(find.byKey(const ValueKey('album_tile_3')));
    await tester.pump();

    expect(events, ['select:1', 'select:3']);
  });

  testWidgets('sends expansion out instead of keeping it', (tester) async {
    final events = <String>[];
    await pumpTile(tester, events: events);

    await tester.tap(find.byKey(const ValueKey('album_expand_1')));
    await tester.pump();

    // Nothing expanded on its own: the caller owns the set.
    expect(events, ['toggle:1']);
    expect(find.text('Iceland'), findsNothing);
  });

  testWidgets('gives a childless album no chevron to tap', (tester) async {
    await pumpTile(
      tester,
      size: narrowViewport,
      album: const AlbumItem(id: 7, name: 'Leaf'),
    );

    expect(find.byKey(const ValueKey('album_expand_7')), findsNothing);
  });

  testWidgets('marks the selected album', (tester) async {
    await pumpTile(tester, selectedAlbumId: 2, expandedIds: const {1});

    final selected = tester.widget<Text>(find.text('Iceland'));
    final unselected = tester.widget<Text>(find.text('Trips'));
    expect(selected.style?.fontWeight, FontWeight.w600);
    expect(unselected.style?.fontWeight, FontWeight.normal);
  });

  testBothViewports('long-press opens the menu of the album under the finger', (
    tester,
    size,
  ) async {
    final events = <String>[];
    await pumpTile(
      tester,
      size: size,
      expandedIds: const {1},
      withMenu: true,
      events: events,
    );

    await tester.longPress(find.byKey(const ValueKey('album_tile_2')));
    await tester.pump();

    expect(events, ['menu:2']);
  });

  testBothViewports('shows a menu button on every row, at any depth', (
    tester,
    size,
  ) async {
    final events = <String>[];
    await pumpTile(
      tester,
      size: size,
      expandedIds: const {1},
      withMenu: true,
      events: events,
    );

    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('album_menu_1')));
    await tester.tap(find.byKey(const ValueKey('album_menu_3')));
    await tester.pump();

    // The button opens the menu without selecting the album under it.
    expect(events, ['menu:1', 'menu:3']);
  });

  testBothViewports('opens at the right-click, and under the button', (
    tester,
    size,
  ) async {
    final positions = <Offset>[];
    final events = <String>[];
    await pumpTile(
      tester,
      size: size,
      withMenu: true,
      positions: positions,
      events: events,
    );

    final row = tester.getCenter(find.byKey(const ValueKey('album_tile_1')));
    await tester.tapAt(row, buttons: kSecondaryButton);
    await tester.pump();
    final button = tester.getRect(find.byKey(const ValueKey('album_menu_1')));
    await tester.tap(find.byKey(const ValueKey('album_menu_1')));
    await tester.pump();

    expect(positions, [row, button.bottomLeft]);
    expect(events, ['menu:1', 'menu:1']);
  });

  testWidgets('offers no menu without a handler', (tester) async {
    final events = <String>[];
    await pumpTile(tester, events: events);

    expect(find.byKey(const ValueKey('album_menu_1')), findsNothing);
    await tester.tap(
      find.byKey(const ValueKey('album_tile_1')),
      buttons: kSecondaryButton,
    );
    await tester.pump();

    expect(events, isEmpty);
  });

  testWidgets('replaces the glyph for a system album', (tester) async {
    await pumpTile(
      tester,
      size: wideViewport,
      album: const AlbumItem(
        id: 5,
        name: 'Favorites',
        isSystem: true,
        isFavorites: true,
      ),
      systemIcon: QuarkIcons.star,
    );

    expect(find.byIcon(QuarkIcons.star), findsOneWidget);
    expect(find.byIcon(QuarkIcons.photo_album_outlined), findsNothing);
  });

  testBothViewports(
    'rows and the chevron are 48dp targets, the chevron named',
    (tester, size) async {
      final events = <String>[];
      await pumpTile(tester, size: size, withMenu: true, events: events);

      final chevron = find.byKey(const ValueKey('album_expand_1'));
      expect(tester.getSize(chevron), const Size.square(48));
      expect(find.byTooltip('Expand ${_tree.name}'), findsOneWidget);
      expect(
        tester.getSize(find.byKey(const ValueKey('album_tile_1'))).height,
        greaterThanOrEqualTo(48),
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('album_menu_1'))),
        const Size.square(48),
      );
      // A tap at the chevron target's edge, clear of the 16px glyph, toggles.
      await tester.tapAt(tester.getTopLeft(chevron) + const Offset(4, 4));
      expect(events, ['toggle:1']);
    },
  );

  testBothViewports('names the chevron for collapsing once expanded', (
    tester,
    size,
  ) async {
    await pumpTile(tester, size: size, expandedIds: const {1});

    expect(find.byTooltip('Collapse ${_tree.name}'), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const ValueKey('album_tile_2'))).height,
      greaterThanOrEqualTo(48),
    );
    await expectTapTargetGuidelines(tester);
  });

  testBothViewports('shows each album cover in place of its glyph (#4194)', (
    tester,
    size,
  ) async {
    await pumpTile(
      tester,
      size: size,
      withCovers: true,
      expandedIds: const {1},
      album: const AlbumItem(
        id: 1,
        name: 'Trips',
        coverId: 'dev:a.jpg',
        children: [
          AlbumItem(id: 2, name: 'Iceland', parentId: 1, coverId: 'dev:b.jpg'),
          AlbumItem(id: 3, name: 'Japan', parentId: 1),
        ],
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('picture_1')), findsOneWidget);
    expect(find.byKey(const ValueKey('picture_2')), findsOneWidget);
    expect(find.byKey(const ValueKey('album_cover_3')), findsNothing);
    // Japan has no cover yet, so it keeps the album glyph.
    expect(find.byIcon(QuarkIcons.photo_album_outlined), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const ValueKey('album_cover_1'))),
      const Size(24, 24),
    );
  });

  testWidgets('a system icon wins over a cover', (tester) async {
    await pumpTile(
      tester,
      withCovers: true,
      systemIcon: QuarkIcons.star,
      album: const AlbumItem(id: 1, name: 'Favorites', coverId: 'dev:a.jpg'),
    );

    expect(find.byKey(const ValueKey('album_cover_1')), findsNothing);
    expect(find.byIcon(QuarkIcons.star), findsOneWidget);
  });
}
