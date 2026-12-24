import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _albums = [
  AlbumItem(id: 1, name: 'Favorites', isSystem: true, isFavorites: true),
  AlbumItem(
    id: 2,
    name: 'Trips',
    itemCount: 3,
    children: [AlbumItem(id: 3, name: 'Iceland', parentId: 2)],
  ),
];

const _allPhotos = ValueKey('album_sidebar_all_photos');

void main() {
  AlbumSidebar sidebar({
    List<AlbumItem> albums = _albums,
    bool isLoading = false,
    String? error,
    bool shrinkWrap = false,
    int? selectedAlbumId,
    bool withAllPhotos = false,
    bool withSort = false,
    AlbumSort sort = AlbumSort.nameAsc,
    bool isSectionExpanded = true,
    bool withSectionToggle = false,
    bool withSmartAlbums = false,
    SmartAlbum? selectedSmartAlbum,
    bool showsOtherView = false,
    List<String>? events,
    bool withCovers = false,
  }) {
    void record(String e) => events?.add(e);
    return AlbumSidebar(
      albums: albums,
      isLoading: isLoading,
      error: error,
      shrinkWrap: shrinkWrap,
      selectedAlbumId: selectedAlbumId,
      showsOtherView: showsOtherView,
      expandedIds: const {2},
      onAlbumSelected: (a) => record('select:${a.id}'),
      onToggleExpanded: (id) => record('toggle:$id'),
      onCreateAlbum: () => record('create'),
      onAlbumMenu: (a, _) => record('menu:${a.id}'),
      onAllPhotosSelected: withAllPhotos ? () => record('all') : null,
      sort: sort,
      onSortChanged: withSort ? (s) => record('sort:${s.id}') : null,
      isSectionExpanded: isSectionExpanded,
      onToggleSection: withSectionToggle ? () => record('section') : null,
      smartAlbums: SmartAlbum.values,
      smartAlbumCounts: const {SmartAlbum.recentlyAdded: 12},
      selectedSmartAlbum: selectedSmartAlbum,
      onSmartAlbumSelected: withSmartAlbums
          ? (smart) => record('smart:${smart.id}')
          : null,
      coverBuilder: withCovers
          ? (context, album) => ColoredBox(
              key: ValueKey('picture_${album.id}'),
              color: Colors.teal,
            )
          : null,
    );
  }

  Widget bounded(Widget child) => Row(
    children: [
      SizedBox(width: 280, child: child),
      const Expanded(child: SizedBox()),
    ],
  );

  /// The primary tint on the row's background, or null when unselected.
  Color? rowTint(WidgetTester tester, Finder row) {
    final box = tester.widget<Container>(
      find.descendant(of: row, matching: find.byType(Container)).first,
    );
    final color = (box.decoration! as BoxDecoration).color;
    return color == Colors.transparent ? null : color;
  }

  FontWeight? labelWeight(WidgetTester tester, String label) =>
      tester.widget<Text>(find.text(label)).style?.fontWeight;

  testBothViewports('fills a bounded parent and emits every action', (
    tester,
    size,
  ) async {
    final events = <String>[];
    await pumpAt(tester, bounded(sidebar(events: events)), size: size);

    expect(tester.takeException(), isNull);
    expect(find.text('Iceland'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('album_create')));
    await tester.tap(find.byKey(const ValueKey('album_tile_2')));
    await tester.tap(find.byKey(const ValueKey('album_expand_2')));
    await tester.longPress(find.byKey(const ValueKey('album_tile_3')));
    await tester.pump();

    expect(events, ['create', 'select:2', 'toggle:2', 'menu:3']);
  });

  testWidgets('a collection keeps its menu, gets its glyph, and has a create '
      'button of its own when asked (#3570)', (tester) async {
    final events = <String>[];
    await pumpAt(
      tester,
      bounded(
        AlbumSidebar(
          albums: const [
            AlbumItem(id: 7, name: 'Screenshots', isCollection: true),
          ],
          expandedIds: const {},
          onAlbumSelected: (_) {},
          onToggleExpanded: (_) {},
          onCreateAlbum: () => events.add('create'),
          onCreateCollection: () => events.add('collection'),
          onAlbumMenu: (a, _) => events.add('menu:${a.id}'),
        ),
      ),
    );

    expect(
      find.descendant(
        of: find.byKey(const ValueKey('album_tile_7')),
        matching: find.byIcon(QuarkIcons.filter_active),
      ),
      findsOneWidget,
    );
    // The + offers both, from a menu.
    await tester.tap(find.byKey(const ValueKey('album_create')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('album_create_collection')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('album_create')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('album_create_album')));
    await tester.pumpAndSettle();
    await tester.longPress(find.byKey(const ValueKey('album_tile_7')));
    await tester.pump();
    expect(events, ['collection', 'create', 'menu:7']);
  });

  testWidgets('without onCreateCollection the + makes an album at once', (
    tester,
  ) async {
    final events = <String>[];
    await pumpAt(tester, bounded(sidebar(events: events)));
    await tester.tap(find.byKey(const ValueKey('album_create')));
    await tester.pumpAndSettle();
    expect(events, ['create']);
    expect(find.byKey(const ValueKey('album_create_collection')), findsNothing);
  });

  testBothViewports('shrink-wraps under unbounded height (#1599)', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: sidebar(shrinkWrap: true, withAllPhotos: true),
          ),
        ],
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(find.text('Albums'), findsOneWidget);
    expect(find.text('All photos'), findsOneWidget);
    expect(find.text('Trips'), findsOneWidget);
  });

  testWidgets('gives system albums their glyph and no menu', (tester) async {
    await pumpAt(tester, bounded(sidebar()));

    expect(find.byIcon(QuarkIcons.star), findsOneWidget);
    final tiles = tester.widgetList<AlbumTreeTile>(find.byType(AlbumTreeTile));
    expect(tiles.firstWhere((t) => t.album.id == 1).onMenu, isNull);
    expect(tiles.firstWhere((t) => t.album.id == 2).onMenu, isNotNull);
    expect(find.byKey(const ValueKey('album_menu_1')), findsNothing);
    expect(find.byKey(const ValueKey('album_menu_2')), findsOneWidget);
  });

  testBothViewports('leads with To-Do: inbox glyph, count and a menu (#978)', (
    tester,
    size,
  ) async {
    final events = <String>[];
    await pumpAt(
      tester,
      bounded(
        sidebar(
          albums: [
            _albums[0],
            const AlbumItem(
              id: 9,
              name: 'To-Do',
              itemCount: 14,
              isCollection: true,
              isInbox: true,
            ),
            _albums[1],
          ],
          withSmartAlbums: true,
          events: events,
        ),
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);
    expect(find.byIcon(QuarkIcons.pending_actions_outlined), findsOneWidget);
    final toDo = find.byKey(const ValueKey('album_tile_9'));
    expect(
      find.descendant(of: toDo, matching: find.text('14')),
      findsOneWidget,
    );
    // Under Favorites, above the smart rows and the user's own albums.
    final y = tester.getTopLeft(find.text('To-Do')).dy;
    expect(tester.getTopLeft(find.text('Favorites')).dy, lessThan(y));
    expect(
      y,
      lessThan(
        tester
            .getTopLeft(
              find.byKey(const ValueKey('album_sidebar_recently_added')),
            )
            .dy,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('album_menu_9')));
    await tester.pump();
    expect(events, ['menu:9']);
  });

  testWidgets('leaves out the sort button without its callback', (
    tester,
  ) async {
    await pumpAt(tester, bounded(sidebar()));

    expect(find.byKey(const ValueKey('album_sort')), findsNothing);
  });

  testBothViewports('offers every order, checks the current one, and reports', (
    tester,
    size,
  ) async {
    final events = <String>[];
    await pumpAt(
      tester,
      bounded(sidebar(withSort: true, sort: AlbumSort.newest, events: events)),
      size: size,
    );

    await tester.tap(find.byKey(const ValueKey('album_sort')));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    for (final option in AlbumSort.values) {
      expect(
        find.byKey(ValueKey('album_sort_option_${option.id}')),
        findsOneWidget,
      );
    }
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('album_sort_option_newest')),
        matching: find.byIcon(QuarkIcons.check),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('album_sort_option_oldest')),
        matching: find.byIcon(QuarkIcons.check),
      ),
      findsNothing,
    );

    await tester.tap(find.byKey(const ValueKey('album_sort_option_name_desc')));
    await tester.pumpAndSettle();

    expect(events, ['sort:name_desc']);
  });

  // Loading, empty and error each keep All photos above them.
  for (final (name, state, expected) in [
    (
      'shows a loader while loading',
      sidebar(isLoading: true, withAllPhotos: true),
      [
        (find.byType(QuarkLoader), findsOneWidget),
        (find.byType(LinearProgressIndicator), findsNothing),
        (find.text('Trips'), findsNothing),
      ],
    ),
    (
      'says so when there are no albums',
      sidebar(albums: const [], withAllPhotos: true),
      [(find.text('No albums yet'), findsOneWidget)],
    ),
    (
      'shows the error',
      sidebar(error: "Couldn't load your albums.", withAllPhotos: true),
      [(find.text("Couldn't load your albums."), findsOneWidget)],
    ),
  ]) {
    testWidgets(name, (tester) async {
      await pumpAt(tester, bounded(state));

      for (final (finder, matcher) in expected) {
        expect(finder, matcher);
      }
      expect(find.byKey(_allPhotos), findsOneWidget);
    });
  }

  // A Material progress bar sweeps whatever the reduced-motion flags say
  // (#2607); the loader pulses instead.
  testBothViewports('keeps a pulsing loader under reduced motion', (
    tester,
    size,
  ) async {
    reduceMotion(tester);
    await pumpAt(tester, bounded(sidebar(isLoading: true)), size: size);

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(findProgressIndicators(), findsNothing);
  });

  testBothViewports('scrolls the smart rows and the status in a short pane', (
    tester,
    size,
  ) async {
    // A wide Photos sidebar hands the albums what its other sections leave
    // (#4187); with no albums to list, the smart rows and the hint scroll
    // rather than overflow.
    for (final state in [
      sidebar(albums: const [], withAllPhotos: true, withSmartAlbums: true),
      sidebar(isLoading: true, withAllPhotos: true, withSmartAlbums: true),
    ]) {
      await pumpAt(
        tester,
        Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: 280, height: 140, child: state),
        ),
        size: size,
      );
      expect(tester.takeException(), isNull);
      expect(find.byKey(_allPhotos), findsOneWidget);
    }
  });

  testWidgets('leaves out All photos without its callback', (tester) async {
    await pumpAt(tester, bounded(sidebar()));

    expect(find.byKey(_allPhotos), findsNothing);
    expect(find.text('All photos'), findsNothing);
  });

  testBothViewports('puts All photos first and reports a tap', (
    tester,
    size,
  ) async {
    final events = <String>[];
    await pumpAt(
      tester,
      bounded(sidebar(withAllPhotos: true, events: events)),
      size: size,
    );

    expect(tester.takeException(), isNull);
    final allPhotosY = tester.getTopLeft(find.byKey(_allPhotos)).dy;
    expect(
      allPhotosY,
      lessThan(
        tester.getTopLeft(find.byKey(const ValueKey('album_tile_1'))).dy,
      ),
    );
    expect(find.byIcon(QuarkIcons.photo_library), findsOneWidget);

    expect(tester.widget<InkWell>(find.byKey(_allPhotos)).onLongPress, isNull);

    await tester.tap(find.byKey(_allPhotos));
    await tester.pump();

    expect(events, ['all']);
  });

  testWidgets('leaves All photos plain while another view shows', (
    tester,
  ) async {
    await pumpAt(
      tester,
      bounded(sidebar(withAllPhotos: true, showsOtherView: true)),
    );

    expect(rowTint(tester, find.byKey(_allPhotos)), isNull);
    expect(labelWeight(tester, 'All photos'), FontWeight.normal);
  });

  testWidgets('highlights All photos when no album is selected', (
    tester,
  ) async {
    await pumpAt(tester, bounded(sidebar(withAllPhotos: true)));

    final allPhotosTint = rowTint(tester, find.byKey(_allPhotos));
    expect(allPhotosTint, isNotNull);
    expect(labelWeight(tester, 'All photos'), FontWeight.w600);
    expect(rowTint(tester, find.byKey(const ValueKey('album_tile_2'))), isNull);

    // Same highlight as a selected album, not merely some highlight.
    await pumpAt(
      tester,
      bounded(sidebar(withAllPhotos: true, selectedAlbumId: 2)),
    );
    expect(
      rowTint(tester, find.byKey(const ValueKey('album_tile_2'))),
      allPhotosTint,
    );
    // And All photos gives the highlight up.
    expect(rowTint(tester, find.byKey(_allPhotos)), isNull);
    expect(labelWeight(tester, 'All photos'), FontWeight.normal);
    expect(labelWeight(tester, 'Trips'), FontWeight.w600);
  });

  testBothViewports('meets the tap target guidelines', (tester, size) async {
    await pumpAt(
      tester,
      Padding(
        padding: const EdgeInsets.all(16),
        child: bounded(sidebar(withAllPhotos: true, withSort: true)),
      ),
      size: size,
    );

    expect(
      tester
          .getSize(find.byKey(const ValueKey('album_sidebar_all_photos')))
          .height,
      greaterThanOrEqualTo(48),
    );
    for (final key in const ['album_create', 'album_sort']) {
      expect(tester.getSize(find.byKey(ValueKey(key))), const Size.square(48));
    }
    await expectTapTargetGuidelines(tester);
  });

  group('whole-section collapse (#3112)', () {
    const toggle = ValueKey('album_section_toggle');

    testWidgets('leaves the label plain without its callback', (tester) async {
      await pumpAt(tester, bounded(sidebar()));

      expect(find.byKey(toggle), findsNothing);
      expect(find.text('Albums'), findsOneWidget);
    });

    testWidgets('reports a tap, and Enter from the keyboard', (tester) async {
      final events = <String>[];
      await pumpAt(
        tester,
        bounded(sidebar(withSectionToggle: true, events: events)),
      );

      expect(find.byTooltip('Collapse albums'), findsOneWidget);
      await tester.tap(find.byKey(toggle));
      Focus.of(tester.element(find.text('Albums'))).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      expect(events, ['section', 'section']);
    });

    for (final shrinkWrap in [false, true]) {
      final layout = shrinkWrap ? 'shrink-wrapped' : 'bounded';

      testBothViewports('collapsed and $layout, drops every row from layout, '
          'focus and semantics, and keeps the header actions', (
        tester,
        size,
      ) async {
        final handle = tester.ensureSemantics();
        final events = <String>[];
        Widget build({required bool expanded}) {
          final child = sidebar(
            shrinkWrap: shrinkWrap,
            isSectionExpanded: expanded,
            withSectionToggle: true,
            withAllPhotos: true,
            withSort: true,
            events: events,
          );
          return shrinkWrap
              ? SingleChildScrollView(child: child)
              : bounded(child);
        }

        await pumpAt(tester, build(expanded: true), size: size);
        final expandedHeight = tester.getSize(find.byType(AlbumSidebar)).height;
        expect(
          tester.getSemantics(find.byKey(toggle)),
          isSemantics(isButton: true, hasExpandedState: true, isExpanded: true),
        );

        await pumpAt(tester, build(expanded: false), size: size);

        expect(tester.takeException(), isNull);
        expect(find.byKey(_allPhotos), findsNothing);
        expect(find.byType(AlbumTreeTile), findsNothing);
        expect(find.text('Trips', skipOffstage: false), findsNothing);
        expect(find.bySemanticsLabel('Trips'), findsNothing);
        expect(find.byTooltip('Expand albums'), findsOneWidget);
        expect(
          tester.getSemantics(find.byKey(toggle)),
          isSemantics(
            isButton: true,
            hasExpandedState: true,
            isExpanded: false,
          ),
        );
        if (shrinkWrap) {
          expect(
            tester.getSize(find.byType(AlbumSidebar)).height,
            lessThan(expandedHeight),
          );
        }

        // Tab walks the header and nothing else.
        final focused = <Key?>{};
        for (var i = 0; i < 6; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          final context = primaryFocus?.context;
          if (context == null) continue;
          focused.add(
            context.findAncestorWidgetOfExactType<AlbumTreeTile>()?.key ??
                context.findAncestorWidgetOfExactType<TextButton>()?.key ??
                context.findAncestorWidgetOfExactType<IconButton>()?.key,
          );
        }
        expect(focused, {
          toggle,
          const ValueKey('album_sort'),
          const ValueKey('album_create'),
        });

        await tester.tap(find.byKey(const ValueKey('album_create')));
        await tester.tap(find.byKey(const ValueKey('album_sort')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('album_sort_option_name_desc')),
        );
        await tester.pumpAndSettle();
        expect(events, ['create', 'sort:name_desc']);
        handle.dispose();
      });
    }

    testWidgets('collapsed, hides the loader, the error and the empty '
        'hint too', (tester) async {
      for (final collapsed in [
        sidebar(isSectionExpanded: false, isLoading: true),
        sidebar(isSectionExpanded: false, error: 'Nope'),
        sidebar(isSectionExpanded: false, albums: const []),
      ]) {
        await pumpAt(tester, bounded(collapsed));
        expect(find.byType(QuarkLoader), findsNothing);
        expect(find.text('Nope'), findsNothing);
        expect(find.text('No albums yet'), findsNothing);
      }
    });

    testBothViewports('turns the chevron, and snaps it under reduced motion', (
      tester,
      size,
    ) async {
      Duration duration() => tester
          .widget<AnimatedRotation>(find.byType(AnimatedRotation))
          .duration;

      await pumpAt(
        tester,
        bounded(sidebar(withSectionToggle: true)),
        size: size,
      );
      expect(duration(), greaterThan(Duration.zero));

      reduceMotion(tester);
      await pumpAt(
        tester,
        bounded(sidebar(withSectionToggle: true, isSectionExpanded: false)),
        size: size,
      );
      expect(duration(), Duration.zero);

      await pumpAt(
        tester,
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: bounded(sidebar(withSectionToggle: true)),
        ),
        size: size,
      );
      expect(duration(), Duration.zero);
    });

    testBothViewports(
      'keeps a 48dp, labeled header a screen reader can press',
      (tester, size) async {
        await pumpAt(
          tester,
          Center(
            child: SizedBox(
              width: 280,
              height: 300,
              child: sidebar(withSectionToggle: true, isSectionExpanded: false),
            ),
          ),
          size: size,
        );
        await expectTapTargetGuidelines(tester);
      },
    );

    testBothViewports('names only the toggle, never a page-sized ancestor '
        '(#3642)', (tester, size) async {
      final handle = tester.ensureSemantics();
      for (final expanded in [true, false]) {
        await pumpAt(
          tester,
          bounded(
            sidebar(withSectionToggle: true, isSectionExpanded: expanded),
          ),
          size: size,
        );
        final message = expanded ? 'Collapse albums' : 'Expand albums';
        final carriers = find.semantics
            .byPredicate((node) {
              final data = node.getSemanticsData();
              return data.label.contains(message) ||
                  data.tooltip.contains(message);
            })
            .evaluate()
            .toList();

        expect(carriers, hasLength(1));
        final node = carriers.single;
        expect(node, same(tester.getSemantics(find.byKey(toggle))));
        expect(
          node,
          isSemantics(
            isButton: true,
            hasExpandedState: true,
            isExpanded: expanded,
            tooltip: message,
          ),
        );
        final toggleSize = tester.getSize(find.byKey(toggle));
        expect(node.rect.width, lessThanOrEqualTo(toggleSize.width));
        expect(node.rect.height, lessThanOrEqualTo(toggleSize.height));
      }
      handle.dispose();
    });
  });

  group('smart albums (#4180)', () {
    const recentlyAdded = ValueKey('album_sidebar_recently_added');
    const recentlyDeleted = ValueKey('album_sidebar_recently_deleted');

    testBothViewports('sit under the system albums with a count, and report', (
      tester,
      size,
    ) async {
      final events = <String>[];
      await pumpAt(
        tester,
        bounded(
          sidebar(withAllPhotos: true, withSmartAlbums: true, events: events),
        ),
        size: size,
      );

      expect(tester.takeException(), isNull);
      final favorites = tester.getTopLeft(find.text('Favorites')).dy;
      final added = tester.getTopLeft(find.byKey(recentlyAdded)).dy;
      final deleted = tester.getTopLeft(find.byKey(recentlyDeleted)).dy;
      final trips = tester.getTopLeft(find.text('Trips')).dy;
      expect(favorites, lessThan(added));
      expect(added, lessThan(deleted));
      expect(deleted, lessThan(trips));
      expect(
        find.descendant(
          of: find.byKey(recentlyAdded),
          matching: find.text('12'),
        ),
        findsOneWidget,
      );
      // System rows: no menu of their own.
      expect(
        find.descendant(
          of: find.byKey(recentlyDeleted),
          matching: find.byType(IconButton),
        ),
        findsNothing,
      );

      await tester.tap(find.byKey(recentlyAdded));
      await tester.tap(find.byKey(recentlyDeleted));
      await tester.pump();
      expect(events, ['smart:recently_added', 'smart:recently_deleted']);
    });

    testBothViewports('the shared library sits right under All photos', (
      tester,
      size,
    ) async {
      final events = <String>[];
      await pumpAt(
        tester,
        bounded(
          sidebar(withAllPhotos: true, withSmartAlbums: true, events: events),
        ),
        size: size,
      );

      const shared = ValueKey('album_sidebar_shared_library');
      final all = tester.getTopLeft(find.byKey(_allPhotos)).dy;
      final library = tester.getTopLeft(find.byKey(shared)).dy;
      expect(all, lessThan(library));
      expect(library, lessThan(tester.getTopLeft(find.text('Favorites')).dy));
      expect(find.byKey(recentlyAdded), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(shared));
      expect(events, ['smart:shared_library']);
    });

    testBothViewports('shrink-wrap under unbounded height', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: sidebar(
                shrinkWrap: true,
                withAllPhotos: true,
                withSmartAlbums: true,
              ),
            ),
          ],
        ),
        size: size,
      );

      expect(tester.takeException(), isNull);
      expect(find.text('Recently added'), findsOneWidget);
      expect(find.text('Recently deleted'), findsOneWidget);
    });

    testWidgets('highlight the selected one instead of All photos', (
      tester,
    ) async {
      await pumpAt(
        tester,
        bounded(
          sidebar(
            withAllPhotos: true,
            withSmartAlbums: true,
            selectedSmartAlbum: SmartAlbum.recentlyDeleted,
          ),
        ),
      );

      expect(rowTint(tester, find.byKey(recentlyDeleted)), isNotNull);
      expect(rowTint(tester, find.byKey(recentlyAdded)), isNull);
      expect(rowTint(tester, find.byKey(_allPhotos)), isNull);
      expect(labelWeight(tester, 'Recently deleted'), FontWeight.w600);
    });

    testWidgets('stay under All photos while the albums load', (tester) async {
      await pumpAt(
        tester,
        bounded(
          sidebar(
            albums: const [],
            isLoading: true,
            withAllPhotos: true,
            withSmartAlbums: true,
          ),
        ),
      );

      expect(find.byKey(recentlyAdded), findsOneWidget);
      expect(find.byKey(recentlyDeleted), findsOneWidget);
    });

    testWidgets('are left out without their callback', (tester) async {
      await pumpAt(tester, bounded(sidebar(withAllPhotos: true)));

      expect(find.byKey(recentlyAdded), findsNothing);
      expect(find.text('Trips'), findsOneWidget);
    });
  });

  testBothViewports('shows user album covers, not system ones (#4194)', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      bounded(
        sidebar(
          withCovers: true,
          albums: const [
            AlbumItem(
              id: 1,
              name: 'Favorites',
              isSystem: true,
              isFavorites: true,
              coverId: 'dev:f.jpg',
            ),
            AlbumItem(
              id: 2,
              name: 'Trips',
              coverId: 'dev:a.jpg',
              children: [
                AlbumItem(
                  id: 3,
                  name: 'Iceland',
                  parentId: 2,
                  coverId: 'dev:b.jpg',
                ),
              ],
            ),
          ],
        ),
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('picture_2')), findsOneWidget);
    expect(find.byKey(const ValueKey('picture_3')), findsOneWidget);
    expect(find.byKey(const ValueKey('picture_1')), findsNothing);
    expect(find.byIcon(QuarkIcons.star), findsOneWidget);
  });

  testBothViewports(
    'shows Shared with me section with owner label and no owner menu',
    (tester, size) async {
      final selected = <int>[];
      await pumpAt(
        tester,
        SizedBox(
          height: 400,
          child: AlbumSidebar(
            albums: const [
              AlbumItem(
                id: 2,
                name: 'My Album',
                itemCount: 3,
                isSharedByMe: true,
              ),
            ],
            sharedAlbums: const [
              AlbumItem(
                id: 99,
                name: 'Family Trip',
                itemCount: 5,
                sharedBy: 'alice',
                canAddPhotos: false,
              ),
            ],
            expandedIds: const {},
            onAlbumSelected: (a) => selected.add(a.id),
            onToggleExpanded: (_) {},
            onCreateAlbum: () {},
            onAlbumMenu: (_, _) {},
          ),
        ),
        size: size,
      );

      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('album_sidebar_shared_heading')),
        findsOneWidget,
      );
      expect(find.text('Shared with me'), findsOneWidget);
      expect(find.text('Shared by alice'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('album_shared_badge_2')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('album_menu_2')), findsOneWidget);
      expect(find.byKey(const ValueKey('album_menu_99')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('album_tile_99')));
      await tester.pump();
      expect(selected, [99]);
    },
  );
}
