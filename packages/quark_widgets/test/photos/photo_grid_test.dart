import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark_widgets/src/photos/photo_grid/photo_grid_geometry.dart';

import '../support/pump.dart';

const _photos = [
  PhotoItem(id: 'a', name: 'a.jpg'),
  PhotoItem(id: 'b', name: 'b.jpg', isRemote: false),
  PhotoItem(id: 'c', name: 'c.jpg'),
];

void main() {
  Future<void> pumpGrid(
    WidgetTester tester, {
    Size size = wideViewport,
    List<PhotoItem> photos = _photos,
    bool isLoading = false,
    String? error,
    bool hasMore = false,
    bool isLoadingMore = false,
    bool selectionMode = false,
    Set<String> selectedIds = const {},
    List<String>? events,
    bool withMenu = false,
    List<PhotoGridSection>? sections,
    ScrollController? controller,
    bool withReorder = false,
  }) {
    void record(String e) => events?.add(e);
    return pumpAt(
      tester,
      CustomScrollView(
        controller: controller,
        slivers: [
          PhotoGrid(
            photos: photos,
            sections: sections,
            crossAxisCount: 3,
            isLoading: isLoading,
            error: error,
            hasMore: hasMore,
            isLoadingMore: isLoadingMore,
            selectionMode: selectionMode,
            selectedIds: selectedIds,
            emptyState: const Center(child: Text('No photos yet')),
            thumbnailBuilder: (context, photo) =>
                ColoredBox(color: Colors.teal, child: Text(photo.name)),
            onTap: (i) => record('tap:$i'),
            onLongPress: (i) => record('long:$i'),
            onDoubleTap: (i) => record('double:$i'),
            onMenu: withMenu ? (i, _) => record('menu:$i') : null,
            onReorder: withReorder
                ? (from, to) => record('reorder:$from>$to')
                : null,
          ),
        ],
      ),
      size: size,
    );
  }

  testBothViewports('lays out every photo and reports taps by index', (
    tester,
    size,
  ) async {
    final events = <String>[];
    await pumpGrid(tester, size: size, events: events);

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('photo_grid')), findsOneWidget);
    expect(find.text('c.jpg'), findsOneWidget);

    // b is a device photo, so no double tap is waiting to swallow its tap.
    await tester.tap(find.byKey(const ValueKey('photo_tile_b')));
    await tester.longPress(find.byKey(const ValueKey('photo_tile_c')));
    await tester.pump();

    expect(events, ['tap:1', 'long:2']);
  });

  testWidgets('offers double tap on remote photos only', (tester) async {
    await pumpGrid(tester);

    PhotoGridTile tile(String id) => tester.widget<PhotoGridTile>(
      find.ancestor(
        of: find.byKey(ValueKey('photo_tile_$id')),
        matching: find.byType(PhotoGridTile),
      ),
    );
    expect(tile('a').onDoubleTap, isNotNull);
    expect(tile('b').onDoubleTap, isNull);
  });

  testWidgets('offers no double tap in selection mode', (tester) async {
    await pumpGrid(tester, selectionMode: true, selectedIds: {'a'});

    expect(find.byKey(const ValueKey('photo_tile_check_a')), findsOneWidget);
    final tiles = tester.widgetList<PhotoGridTile>(find.byType(PhotoGridTile));
    expect(tiles.every((t) => t.onDoubleTap == null), isTrue);
    expect(tiles.first.isSelected, isTrue);
  });

  testWidgets('gives every tile a menu outside selection mode', (tester) async {
    final events = <String>[];
    await pumpGrid(tester, events: events, withMenu: true);

    await tester.tap(find.byKey(const ValueKey('photo_tile_menu_c')));
    // c is remote, so the tile's double tap holds the tap until it times out.
    await tester.pump(kDoubleTapTimeout);
    expect(events, ['menu:2']);
  });

  testWidgets('offers no menu on a device photo (#2276)', (tester) async {
    await pumpGrid(tester, withMenu: true);

    // b is a device photo: nothing on the Quark to act on.
    expect(find.byKey(const ValueKey('photo_tile_menu_a')), findsOneWidget);
    expect(find.byKey(const ValueKey('photo_tile_menu_b')), findsNothing);
  });

  testWidgets('a long press can stay selection with a menu', (tester) async {
    final events = <String>[];
    await pumpAt(
      tester,
      CustomScrollView(
        slivers: [
          PhotoGrid(
            photos: _photos,
            crossAxisCount: 3,
            emptyState: const SizedBox(),
            thumbnailBuilder: (context, photo) =>
                const ColoredBox(color: Colors.teal),
            onTap: (_) {},
            onLongPress: (i) => events.add('long:$i'),
            onMenu: (i, _) => events.add('menu:$i'),
            longPressOpensMenu: false,
          ),
        ],
      ),
    );

    await tester.longPress(find.byKey(const ValueKey('photo_tile_a')));
    await tester.pump();

    expect(events, ['long:0']);
  });

  testWidgets('offers no menu in selection mode', (tester) async {
    await pumpGrid(tester, withMenu: true, selectionMode: true);

    expect(find.byKey(const ValueKey('photo_tile_menu_a')), findsNothing);
  });

  testWidgets('shows a spinner while the first load has no photos', (
    tester,
  ) async {
    await pumpGrid(tester, photos: const [], isLoading: true);

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.text('No photos yet'), findsNothing);
  });

  testWidgets('keeps the photos on screen while refreshing', (tester) async {
    await pumpGrid(tester, isLoading: true);

    expect(find.byKey(const ValueKey('photo_grid')), findsOneWidget);
  });

  testWidgets('shows the error', (tester) async {
    await pumpGrid(tester, error: "Couldn't load your photos.");

    expect(find.text("Couldn't load your photos."), findsOneWidget);
    expect(find.byKey(const ValueKey('photo_grid')), findsNothing);
  });

  testWidgets('shows the caller empty state', (tester) async {
    await pumpGrid(tester, photos: const []);

    expect(find.text('No photos yet'), findsOneWidget);
  });

  testWidgets('appends a spinner cell while there is another page', (
    tester,
  ) async {
    await pumpGrid(tester, hasMore: true);

    expect(
      find.byKey(const ValueKey('photo_grid_loading_more')),
      findsOneWidget,
    );
  });

  group('sections', () {
    final many = [
      for (var i = 0; i < 60; i++) PhotoItem(id: 'p$i', name: 'p$i.jpg'),
    ];
    const split = [
      PhotoGridSection(id: '2025-03', label: 'March 2025', count: 30),
      PhotoGridSection(id: '2025-02', label: 'February 2025', count: 30),
    ];

    Rect header(WidgetTester tester, String id) =>
        tester.getRect(find.byKey(ValueKey('photo_grid_section_$id')));

    testWidgets('heads each run and still reports whole-list indices', (
      tester,
    ) async {
      final events = <String>[];
      await pumpGrid(
        tester,
        events: events,
        sections: const [
          PhotoGridSection(id: 'mar', label: 'March 2025', count: 2),
          PhotoGridSection(id: 'feb', label: 'February 2025', count: 1),
        ],
      );

      expect(find.byKey(const ValueKey('photo_grid')), findsOneWidget);
      expect(find.text('March 2025'), findsOneWidget);
      expect(find.text('February 2025'), findsOneWidget);
      expect(header(tester, 'mar').top, lessThan(header(tester, 'feb').top));

      // b is a device photo, so its tap is not held for a double tap.
      await tester.longPress(find.byKey(const ValueKey('photo_tile_c')));
      await tester.tap(find.byKey(const ValueKey('photo_tile_b')));
      await tester.pump();

      expect(events, ['long:2', 'tap:1']);
    });

    testBothViewports('pins the current header while its run scrolls past', (
      tester,
      size,
    ) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await pumpGrid(
        tester,
        size: size,
        photos: many,
        sections: split,
        controller: controller,
      );
      final top = tester.getTopLeft(find.byType(CustomScrollView)).dy;

      controller.jumpTo(40);
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(header(tester, '2025-03').top, top);

      // Deep into the second run, its header has pushed the first one out.
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pump();

      expect(header(tester, '2025-02').top, top);
      expect(
        find.byKey(const ValueKey('photo_grid_section_2025-03')).hitTestable(),
        findsNothing,
      );
    });

    testWidgets('draws no header for an empty run', (tester) async {
      await pumpGrid(
        tester,
        sections: const [
          PhotoGridSection(id: 'none', label: 'January 2025', count: 0),
          PhotoGridSection(id: 'all', label: 'December 2024', count: 3),
        ],
      );

      expect(find.text('January 2025'), findsNothing);
      expect(find.text('December 2024'), findsOneWidget);
    });

    testWidgets('appends the spinner after the last run', (tester) async {
      await pumpGrid(
        tester,
        hasMore: true,
        sections: const [
          PhotoGridSection(id: 'mar', label: 'March 2025', count: 3),
        ],
      );

      expect(
        find.byKey(const ValueKey('photo_grid_loading_more')),
        findsOneWidget,
      );
    });

    testBothViewports('survives a long label', (tester, size) async {
      await pumpGrid(
        tester,
        size: size,
        sections: [
          PhotoGridSection(id: 'long', label: 'Vacation ' * 40, count: 3),
        ],
      );

      expect(tester.takeException(), isNull);
    });

    for (final (label, brightness, tokens) in [
      ('dark', Brightness.dark, QuarkTokens.dark),
      ('light', Brightness.light, QuarkTokens.light),
    ]) {
      testWidgets('$label: the header is opaque in the background token', (
        tester,
      ) async {
        await pumpAt(
          tester,
          CustomScrollView(
            slivers: [
              PhotoGrid(
                photos: _photos,
                crossAxisCount: 3,
                sections: const [
                  PhotoGridSection(id: 'mar', label: 'March 2025', count: 3),
                ],
                emptyState: const SizedBox(),
                thumbnailBuilder: (context, photo) => const SizedBox(),
                onTap: (_) {},
                onLongPress: (_) {},
              ),
            ],
          ),
          brightness: brightness,
        );

        final box = tester.widget<ColoredBox>(
          find
              .descendant(
                of: find.byKey(const ValueKey('photo_grid_section_mar')),
                matching: find.byType(ColoredBox),
              )
              .first,
        );
        expect(box.color, tokens.background);
      });
    }
  });

  testBothViewports('names every tile for a screen reader', (
    tester,
    size,
  ) async {
    await pumpGrid(tester, size: size, withMenu: true);

    await expectTapTargetGuidelines(tester);
  });

  /// #3349: a tile scrolled far enough away is disposed. Coming back builds
  /// it afresh, and its thumbnail is asked for its own photo, not whichever
  /// photo last used that slot.
  testWidgets('rebuilds each tile with its own photo after scrolling '
      'away and back', (tester) async {
    final photos = [
      for (var i = 0; i < 300; i++) PhotoItem(id: 'p$i', name: 'p$i.jpg'),
    ];
    final built = <String>[];
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await pumpAt(
      tester,
      CustomScrollView(
        controller: controller,
        slivers: [
          PhotoGrid(
            photos: photos,
            crossAxisCount: 3,
            emptyState: const SizedBox(),
            thumbnailBuilder: (context, photo) {
              built.add(photo.id);
              return Text(photo.name);
            },
            onTap: (_) {},
            onLongPress: (_) {},
          ),
        ],
      ),
    );
    final first = [
      for (final photo in photos)
        if (find
            .byKey(ValueKey('photo_tile_${photo.id}'))
            .evaluate()
            .isNotEmpty)
          photo,
    ];
    expect(first, isNotEmpty);

    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    for (final photo in first) {
      expect(find.byKey(ValueKey('photo_tile_${photo.id}')), findsNothing);
    }

    built.clear();
    controller.jumpTo(0);
    await tester.pump();
    for (final photo in first) {
      final tile = find.byKey(ValueKey('photo_tile_${photo.id}'));
      expect(tile, findsOneWidget);
      expect(
        find.descendant(of: tile, matching: find.text(photo.name)),
        findsOneWidget,
      );
      expect(built, contains(photo.id), reason: '${photo.id} was not rebuilt');
    }
  });

  testWidgets('scrolling a section in does not rebuild the tiles of the ones '
      'still on screen (#5785)', (tester) async {
    final photos = [
      for (var i = 0; i < 300; i++) PhotoItem(id: '$i', name: '$i.jpg'),
    ];
    final built = <String, int>{};
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await pumpAt(
      tester,
      CustomScrollView(
        controller: controller,
        slivers: [
          PhotoGrid(
            photos: photos,
            sections: [
              for (var s = 0; s < 100; s++)
                PhotoGridSection(id: '$s', label: 'Day $s', count: 3),
            ],
            crossAxisCount: 3,
            emptyState: const SizedBox.shrink(),
            thumbnailBuilder: (context, photo) {
              built.update(photo.id, (n) => n + 1, ifAbsent: () => 1);
              return Text(photo.name);
            },
            onTap: (_) {},
            onLongPress: (_) {},
          ),
        ],
      ),
      size: narrowViewport,
    );

    final before = built.length;
    for (var i = 1; i <= 4; i++) {
      controller.jumpTo(i * 50);
      await tester.pump();
    }

    expect(built.length, greaterThan(before), reason: 'no section came in');
    expect(built.values, everyElement(1));
  });

  group('range and drag select (#4171)', () {
    List<PhotoItem> many(int n) => [
      for (var i = 0; i < n; i++) PhotoItem(id: 'p$i', name: 'p$i.jpg'),
    ];

    Future<void> pumpSelectable(
      WidgetTester tester,
      Size size,
      List<String> events, {
      int count = 30,
      int columns = 3,
      List<PhotoGridSection>? sections,
      ScrollController? controller,
    }) => pumpAt(
      tester,
      CustomScrollView(
        controller: controller,
        slivers: [
          PhotoGrid(
            photos: many(count),
            sections: sections,
            crossAxisCount: columns,
            selectionMode: true,
            emptyState: const SizedBox(),
            thumbnailBuilder: (context, photo) =>
                ColoredBox(color: Colors.teal, child: Text(photo.name)),
            onTap: (i) => events.add('tap:$i'),
            onLongPress: (i) => events.add('long:$i'),
            onRangeSelect: (i) => events.add('range:$i'),
            onDragSelectStart: () => events.add('start'),
            onDragSelectUpdate: (indices) =>
                events.add('drag:${indices.join(',')}'),
            onDragSelectEnd: () => events.add('end'),
          ),
        ],
      ),
      size: size,
    );

    Offset at(WidgetTester tester, int i) =>
        tester.getCenter(find.byKey(ValueKey('photo_tile_p$i')));

    testWidgets('a shift-click reports a range, a click a tap', (tester) async {
      final events = <String>[];
      await pumpSelectable(tester, wideViewport, events);

      await tester.tap(find.byKey(const ValueKey('photo_tile_p0')));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.tap(find.byKey(const ValueKey('photo_tile_p4')));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();

      expect(events, ['tap:0', 'range:4']);
    });

    testBothViewports('a mouse drag across two rows selects the tiles it '
        'crossed', (tester, size) async {
      final events = <String>[];
      await pumpSelectable(tester, size, events);

      final drag = await tester.startGesture(
        at(tester, 0),
        kind: PointerDeviceKind.mouse,
      );
      await drag.moveTo(at(tester, 1));
      await tester.pump();
      await drag.moveTo(at(tester, 4));
      await tester.pump();
      await drag.up();
      await tester.pump();

      // A rubber band from the first row's first tile to the second row's
      // second: two rows of two, not the whole run between them.
      expect(events, ['start', 'drag:0,1', 'drag:0,1,3,4', 'end']);
    });

    testWidgets('a long press then a swipe across a row selects it, '
        'and swiping back gives it back', (tester) async {
      final events = <String>[];
      await pumpSelectable(tester, wideViewport, events);

      final drag = await tester.startGesture(at(tester, 0));
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      await drag.moveTo(at(tester, 1));
      await tester.pump();
      await drag.moveTo(at(tester, 2));
      await tester.pump();
      await drag.moveTo(at(tester, 1));
      await tester.pump();
      await drag.moveTo(at(tester, 0));
      await tester.pump();
      await drag.up();
      await tester.pump();

      expect(events, [
        'long:0',
        'start',
        'drag:0,1',
        'drag:0,1,2',
        'drag:0,1',
        'drag:0',
        'end',
      ]);
    });

    testWidgets('a swipe down after a long press takes the run in grid '
        'order', (tester) async {
      final events = <String>[];
      await pumpSelectable(tester, wideViewport, events);

      final drag = await tester.startGesture(at(tester, 1));
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      await drag.moveTo(at(tester, 3));
      await tester.pump();
      await drag.up();

      expect(events, ['long:1', 'start', 'drag:1,2,3', 'end']);
    });

    testWidgets('a plain swipe scrolls and selects nothing', (tester) async {
      final events = <String>[];
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await pumpSelectable(
        tester,
        wideViewport,
        events,
        controller: controller,
      );

      await tester.dragFrom(at(tester, 3), const Offset(0, -200));
      await tester.pumpAndSettle();

      expect(controller.offset, greaterThan(0));
      expect(events, isEmpty);
    });

    testBothViewports('a drag held at the bottom edge scrolls the grid and '
        'keeps selecting', (tester, size) async {
      final events = <String>[];
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await pumpSelectable(
        tester,
        size,
        events,
        count: 90,
        controller: controller,
      );

      final drag = await tester.startGesture(
        at(tester, 0),
        kind: PointerDeviceKind.mouse,
      );
      await drag.moveTo(at(tester, 1));
      await tester.pump();
      await drag.moveTo(Offset(at(tester, 1).dx, size.height - 4));
      for (var i = 0; i < 120; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await drag.up();
      await tester.pump();

      expect(controller.offset, greaterThan(0));
      final last = events.lastWhere((e) => e.startsWith('drag:'));
      final indices = last.substring(5).split(',').map(int.parse);
      expect(indices.reduce((a, b) => a > b ? a : b), greaterThan(15));
      expect(indices.every((i) => i % 3 != 2), isTrue, reason: 'two columns');
      expect(events.last, 'end');
    });

    testBothViewports('a rubber band counts columns within each section', (
      tester,
      size,
    ) async {
      final events = <String>[];
      await pumpSelectable(
        tester,
        size,
        events,
        count: 20,
        columns: 8,
        sections: const [
          PhotoGridSection(id: 'a', label: 'March 2025', count: 4),
          PhotoGridSection(id: 'b', label: 'February 2025', count: 16),
        ],
      );

      final drag = await tester.startGesture(
        at(tester, 2),
        kind: PointerDeviceKind.mouse,
      );
      await drag.moveTo(at(tester, 1));
      await tester.pump();
      await drag.moveTo(at(tester, 13));
      await tester.pump();
      await drag.up();

      expect(events, ['start', 'drag:1,2', 'drag:1,2,5,6,13,14', 'end']);
    });

    testWidgets('without drag callbacks a mouse drag selects nothing', (
      tester,
    ) async {
      final events = <String>[];
      await pumpGrid(tester, events: events, selectionMode: true);

      final drag = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('photo_tile_a'))),
        kind: PointerDeviceKind.mouse,
      );
      await drag.moveTo(
        tester.getCenter(find.byKey(const ValueKey('photo_tile_c'))),
      );
      await drag.up();
      await tester.pump(kDoubleTapTimeout);

      expect(events, isEmpty);
    });
  });

  group('a library laid out before it has loaded (#4494)', () {
    // 2 photos, then 98 slots not loaded yet, in sections of 40 and 60.
    final library = [
      const PhotoItem(id: 'a', name: 'a.jpg'),
      const PhotoItem(id: 'b', name: 'b.jpg'),
      for (var i = 2; i < 100; i++) PhotoItem.placeholder(id: 'slot$i'),
    ];
    const sections = [
      PhotoGridSection(id: 'march', label: 'March 2025', count: 40),
      PhotoGridSection(id: 'february', label: 'February 2025', count: 60),
    ];

    Future<GlobalKey<PhotoGridState>> pumpLibrary(
      WidgetTester tester,
      Size size, {
      List<PhotoGridSection>? sections,
      List<int>? shown,
      List<String>? events,
    }) async {
      final key = GlobalKey<PhotoGridState>();
      await pumpAt(
        tester,
        CustomScrollView(
          slivers: [
            // Something above the grid, which its offsets have to allow for.
            const SliverToBoxAdapter(child: SizedBox(height: 120)),
            PhotoGrid(
              key: key,
              photos: library,
              sections: sections,
              crossAxisCount: 4,
              emptyState: const SizedBox(),
              thumbnailBuilder: (context, photo) =>
                  ColoredBox(color: Colors.teal, child: Text(photo.name)),
              onTap: (i) => events?.add('tap:$i'),
              onLongPress: (i) => events?.add('long:$i'),
              onPlaceholderShown: shown?.add,
            ),
          ],
        ),
        size: size,
      );
      return key;
    }

    testBothViewports('draws a placeholder for every slot not loaded, and '
        'asks for each after the frame that built it', (tester, size) async {
      final shown = <int>[];
      final events = <String>[];
      await pumpLibrary(tester, size, shown: shown, events: events);
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('a.jpg'), findsOne);
      final slot = find.byKey(const ValueKey('photo_grid_placeholder_slot2'));
      expect(slot, findsOne);
      // Square, like the photos beside it.
      expect(
        tester.getSize(slot),
        tester.getSize(find.byKey(const ValueKey('photo_tile_a'))),
      );
      expect(shown, contains(2));
      // Only what was built is asked for, not the whole library.
      expect(shown, isNot(contains(99)));

      // A placeholder has nothing to tap.
      await tester.tap(slot, warnIfMissed: false);
      await tester.pump();
      expect(events, isEmpty);
    });

    for (final sectioned in [false, true]) {
      final label = sectioned ? 'under section headers' : 'without sections';
      testBothViewports('jumps to any photo and reports the one at the top, '
          '$label', (tester, size) async {
        final shown = <int>[];
        final key = await pumpLibrary(
          tester,
          size,
          sections: sectioned ? sections : null,
          shown: shown,
        );
        final grid = key.currentState!;
        expect(grid.indexAtTop, 0);

        grid.jumpToIndex(61);
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);
        // The row holding 61 is the first in view: 60 to 63, four across,
        // or under February's header, 60 starting its rows at 40 + 20.
        expect(grid.indexAtTop, 60);
        final slot = find.byKey(
          const ValueKey('photo_grid_placeholder_slot61'),
        );
        expect(slot, findsOne);
        final header = sectioned
            ? tester
                  .getBottomLeft(
                    find.byKey(const ValueKey('photo_grid_section_february')),
                  )
                  .dy
            : 0.0;
        expect(tester.getTopLeft(slot).dy, closeTo(header, 2.5));
        // The jump built the slots it landed on, which asks for them.
        expect(shown, contains(61));

        // A section's first photo shows with its header in place.
        if (sectioned) {
          grid.jumpToIndex(40);
          await tester.pump();
          expect(grid.indexAtTop, 40);
          expect(
            tester
                .getTopLeft(
                  find.byKey(const ValueKey('photo_grid_section_february')),
                )
                .dy,
            0,
          );
        }
      });
    }
  });

  group('reorder (#4194)', () {
    const tileA = ValueKey('photo_tile_a');
    const tileC = ValueKey('photo_tile_c');

    testWidgets('a mouse drags a photo onto another at once', (tester) async {
      final events = <String>[];
      await pumpGrid(tester, events: events, withReorder: true);

      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(tileA)),
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(const Offset(24, 0));
      await tester.pump();
      await gesture.moveTo(tester.getCenter(find.byKey(tileC)));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();

      expect(events, ['reorder:0>2']);
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('a finger holds a photo first, then drags it', (tester) async {
      final events = <String>[];
      await pumpGrid(tester, events: events, withReorder: true, withMenu: true);

      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(tileC)),
      );
      // Past the 300ms hold that picks a photo up, short of a long press.
      await tester.pump(const Duration(milliseconds: 350));
      await gesture.moveTo(tester.getCenter(find.byKey(tileA)));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();

      // The hold picked the photo up: no menu opened and nothing selected.
      expect(events, ['reorder:2>0']);
    }, variant: TargetPlatformVariant.mobile());

    testWidgets('a swipe that does not wait moves nothing', (tester) async {
      final events = <String>[];
      await pumpGrid(tester, events: events, withReorder: true);

      await tester.dragFrom(
        tester.getCenter(find.byKey(tileC)),
        tester.getCenter(find.byKey(tileA)) -
            tester.getCenter(find.byKey(tileC)),
      );
      await tester.pumpAndSettle();

      expect(events.where((e) => e.startsWith('reorder')), isEmpty);
    }, variant: TargetPlatformVariant.mobile());

    testWidgets('dropping a photo on itself moves nothing', (tester) async {
      final events = <String>[];
      await pumpGrid(tester, events: events, withReorder: true);

      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(tileA)),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await gesture.moveBy(const Offset(4, 4));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();

      expect(events.where((e) => e.startsWith('reorder')), isEmpty);
    });

    testWidgets('nothing is draggable while selecting', (tester) async {
      await pumpGrid(tester, withReorder: true, selectionMode: true);

      expect(find.byType(LongPressDraggable<int>), findsNothing);
      expect(find.byType(Draggable<int>), findsNothing);
    });
  });

  group('geometry visibleSections (#4669)', () {
    test(
      'returns null without sections or on empty/non-overlapping ranges',
      () {
        final flat = PhotoGridGeometry(
          crossAxisExtent: 400,
          crossAxisCount: 4,
          gap: 2,
          headerExtent: 40,
          photoCount: 10,
        );
        expect(flat.hasSections, isFalse);
        expect(flat.totalExtent, greaterThan(0));
        expect(flat.visibleSections(0, 100), isNull);

        final empty = PhotoGridGeometry(
          crossAxisExtent: 400,
          crossAxisCount: 4,
          gap: 2,
          headerExtent: 40,
          photoCount: 0,
        );
        expect(empty.totalExtent, 0);

        final sectioned = PhotoGridGeometry(
          crossAxisExtent: 400,
          crossAxisCount: 4,
          gap: 2,
          headerExtent: 40,
          photoCount: 12,
          sectionCounts: const [4, 4, 4],
        );
        expect(sectioned.sectionCount, 3);
        expect(sectioned.visibleSections(100, 100), isNull);
        expect(sectioned.visibleSections(-200, 0), isNull);
        expect(
          sectioned.visibleSections(
            sectioned.totalExtent,
            sectioned.totalExtent + 100,
          ),
          isNull,
        );
      },
    );

    test('computes inclusive overlapping range with exact boundaries', () {
      final geometry = PhotoGridGeometry(
        crossAxisExtent: 400,
        crossAxisCount: 4,
        gap: 2,
        headerExtent: 40,
        photoCount: 20,
        sectionCounts: const [4, 8, 4, 4],
      );
      final s0End = geometry.sectionEnd(0);
      final s1Start = geometry.sectionStart(1);
      final s1End = geometry.sectionEnd(1);
      final s2Start = geometry.sectionStart(2);
      expect(s0End, s1Start);

      expect(geometry.visibleSections(0, s0End), (first: 0, last: 0));
      expect(geometry.visibleSections(s1Start, s1End), (first: 1, last: 1));
      expect(geometry.visibleSections(0, s1Start + 1), (first: 0, last: 1));
      expect(geometry.visibleSections(s2Start, geometry.totalExtent + 50), (
        first: 2,
        last: 3,
      ));
    });
  });

  group('lazy sections (#4669)', () {
    Finder builtHeaders() => find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('photo_grid_section_'),
    );

    Finder builtPlaceholders() => find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith(
            'photo_grid_placeholder_',
          ),
    );

    for (final (label, sectionCount, perSection) in [
      ('2000 photos in 120 sections', 120, 17),
      ('1500 single-photo day sections', 1500, 1),
    ]) {
      testBothViewports('$label builds only near-viewport sections on open', (
        tester,
        size,
      ) async {
        final total = sectionCount * perSection;
        final photos = [
          for (var i = 0; i < total; i++) PhotoItem.placeholder(id: 's$i'),
        ];
        final sections = [
          for (var s = 0; s < sectionCount; s++)
            PhotoGridSection(id: 'd$s', label: 'Day $s', count: perSection),
        ];
        final shown = <int>[];
        final key = GlobalKey<PhotoGridState>();

        await pumpAt(
          tester,
          CustomScrollView(
            slivers: [
              PhotoGrid(
                key: key,
                photos: photos,
                sections: sections,
                crossAxisCount: 4,
                emptyState: const SizedBox(),
                thumbnailBuilder: (context, photo) => const SizedBox(),
                onTap: (_) {},
                onLongPress: (_) {},
                onPlaceholderShown: shown.add,
              ),
            ],
          ),
          size: size,
        );
        await tester.pump();

        expect(tester.takeException(), isNull);
        final headerCount = builtHeaders().evaluate().length;
        final tileCount = builtPlaceholders().evaluate().length;
        expect(headerCount, greaterThan(0));
        expect(headerCount, lessThan(25));
        expect(tileCount, greaterThan(0));
        expect(tileCount, lessThan(140));
        expect(shown, isNotEmpty);
        expect(shown.reduce((a, b) => a > b ? a : b), lessThan(140));

        // Jumping deep into the grid mounts only the target window and frees
        // the initial section.
        shown.clear();
        const targetIndex = 1200;
        key.currentState!.jumpToIndex(targetIndex);
        await tester.pump();
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey('photo_grid_section_d0')),
          findsNothing,
        );
        expect(shown, isNotEmpty);
        expect(
          shown.any((idx) => idx >= targetIndex && idx < targetIndex + 100),
          isTrue,
        );
      });
    }

    testWidgets('builds zero sections while wholly below the viewport cache', (
      tester,
    ) async {
      final photos = [
        for (var i = 0; i < 60; i++) PhotoItem.placeholder(id: 's$i'),
      ];
      const sections = [
        PhotoGridSection(id: 'a', label: 'March 2025', count: 30),
        PhotoGridSection(id: 'b', label: 'February 2025', count: 30),
      ];
      final shown = <int>[];
      final controller = ScrollController();
      addTearDown(controller.dispose);

      await pumpAt(
        tester,
        CustomScrollView(
          controller: controller,
          slivers: [
            const SliverToBoxAdapter(child: SizedBox(height: 2400)),
            PhotoGrid(
              photos: photos,
              sections: sections,
              crossAxisCount: 4,
              emptyState: const SizedBox(),
              thumbnailBuilder: (context, photo) => const SizedBox(),
              onTap: (_) {},
              onLongPress: (_) {},
              onPlaceholderShown: shown.add,
            ),
          ],
        ),
        size: narrowViewport,
      );
      await tester.pump();

      expect(builtHeaders(), findsNothing);
      expect(builtPlaceholders(), findsNothing);
      expect(shown, isEmpty);

      controller.jumpTo(2400);
      await tester.pump();
      await tester.pump();

      expect(builtHeaders(), findsWidgets);
      expect(shown, isNotEmpty);
    });
  });
}
