import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import 'package:quark_widgets/src/core/drag_edge_scroll.dart';

import '../support/pump.dart';

/// Carrying photos out of a grid and onto the albums beside it (#5876).
void main() {
  const summer = AlbumItem(id: 1, name: 'Summer', itemCount: 3);
  const trips = AlbumItem(
    id: 2,
    name: 'Trips',
    children: [AlbumItem(id: 3, name: 'Paris', parentId: 2)],
  );
  const viewOnly = AlbumItem(id: 4, name: 'Theirs', canAddPhotos: false);

  late List<String> log;
  late Set<String> selected;
  late bool selecting;
  setUp(() {
    log = [];
    selected = {};
    selecting = false;
  });

  Finder tile(int i) => find.byKey(ValueKey('photo_tile_p$i'));
  Finder album(int id) => find.byKey(ValueKey('album_tile_$id'));
  final count = find.byKey(const ValueKey('photo_carry_count'));

  Future<void> pump(
    WidgetTester tester, {
    bool reduceMotion = false,
    bool custom = false,
    List<AlbumItem> albums = const [summer, trips, viewOnly],
    int? showing,
  }) async {
    var carrying = false;
    AlbumItem? made;
    final expanded = <int>{};
    await pumpAt(
      tester,
      Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(disableAnimations: reduceMotion),
          child: StatefulBuilder(
            builder: (context, setState) => Row(
              children: [
                SizedBox(
                  width: 280,
                  child: AlbumSidebar(
                    albums: albums,
                    expandedIds: expanded,
                    selectedAlbumId: showing,
                    onAlbumSelected: (_) {},
                    onToggleExpanded: (id) => setState(() => expanded.add(id)),
                    onCreateAlbum: () {},
                    isCarrying: carrying,
                    newAlbum: made,
                    newAlbumNameProblem: (name) =>
                        name == 'Summer' ? 'Taken' : null,
                    onPhotosDroppedOnNew: (photos) => setState(() {
                      log.add('new: ${photos.ids.join(',')}');
                      made = const AlbumItem(id: 9, name: 'New album');
                    }),
                    onNewAlbumNamed: (name) => setState(() {
                      log.add('named $name');
                      made = null;
                    }),
                    onPhotosDropped: (album, photos) =>
                        log.add('${album.name}: ${photos.ids.join(',')}'),
                  ),
                ),
                Expanded(
                  child: CustomScrollView(
                    slivers: [
                      PhotoGrid(
                        photos: [
                          for (var i = 0; i < 6; i++)
                            PhotoItem(id: 'p$i', name: '$i', isRemote: i != 5),
                        ],
                        crossAxisCount: 4,
                        emptyState: const SizedBox(),
                        thumbnailBuilder: (_, _) =>
                            const ColoredBox(color: Colors.teal),
                        selectionMode: selecting,
                        selectedIds: selected,
                        onTap: (i) => log.add('tap $i'),
                        onLongPress: (_) {},
                        onSelect: (i) => log.add('select $i'),
                        onDragSelectUpdate: (i) => log.add('cover $i'),
                        onReorder: custom
                            ? (from, to) => log.add('move $from to $to')
                            : null,
                        onCarryStart: (ids) => setState(() => carrying = true),
                        onCarryEnd: () {
                          log.add('end');
                          setState(() => carrying = false);
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      size: wideViewport,
    );
  }

  Future<TestGesture> lift(WidgetTester tester, Finder from) async {
    final mouse = await tester.startGesture(
      tester.getCenter(from),
      kind: PointerDeviceKind.mouse,
    );
    await mouse.moveBy(const Offset(0, 12));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    return mouse;
  }

  Future<void> drop(WidgetTester tester, TestGesture mouse, Finder on) async {
    await mouse.moveTo(tester.getCenter(on));
    await tester.pump();
    await mouse.up();
    await tester.pumpAndSettle();
  }

  double opacityOf(WidgetTester tester, Finder row) => tester
      .widget<AnimatedOpacity>(
        find.ancestor(of: row, matching: find.byType(AnimatedOpacity)).first,
      )
      .opacity;

  testWidgets('one photo goes into the album it is dropped on', (tester) async {
    await pump(tester);
    final mouse = await lift(tester, tile(0));
    expect(count, findsNothing);
    await drop(tester, mouse, album(1));
    expect(log, ['Summer: p0', 'end']);
  });

  testWidgets('a selected photo brings the selection, another only itself', (
    tester,
  ) async {
    selecting = true;
    selected = {'p0', 'p2', 'p3'};
    await pump(tester);
    var mouse = await lift(tester, tile(2));
    expect(tester.widget<Text>(count).data, '3');
    await drop(tester, mouse, album(1));
    mouse = await lift(tester, tile(1));
    expect(count, findsNothing);
    await drop(tester, mouse, album(1));
    expect(log, ['Summer: p0,p2,p3', 'end', 'Summer: p1', 'end']);
  });

  testWidgets('albums that cannot take the photos fade and take nothing', (
    tester,
  ) async {
    await pump(tester, showing: 1);
    expect(opacityOf(tester, album(4)), 1);
    final mouse = await lift(tester, tile(0));
    expect(opacityOf(tester, album(2)), 1);
    // The one it is view only, and the one showing already has the photo.
    expect(opacityOf(tester, album(4)), lessThan(0.5));
    expect(opacityOf(tester, album(1)), lessThan(0.5));
    await drop(tester, mouse, album(4));
    expect(log, ['end']);
    expect(opacityOf(tester, album(4)), 1);
  });

  testWidgets('Escape puts the photos back, wherever they are', (tester) async {
    await pump(tester);
    final mouse = await lift(tester, tile(0));
    await mouse.moveTo(tester.getCenter(album(1)));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(log, ['end']);
    await mouse.up();
    await tester.pumpAndSettle();
    expect(log, ['end']);
    // It can be picked up again.
    await drop(tester, await lift(tester, tile(0)), album(1));
    expect(log, ['end', 'Summer: p0', 'end']);
  });

  testWidgets('a shaky click still opens the photo', (tester) async {
    await pump(tester);
    final mouse = await tester.startGesture(
      tester.getCenter(tile(0)),
      kind: PointerDeviceKind.mouse,
    );
    await mouse.moveBy(const Offset(3, 2));
    await mouse.up();
    await tester.pumpAndSettle();
    expect(log, ['tap 0']);
  });

  testWidgets('pausing on an album opens the ones inside it', (tester) async {
    await pump(tester);
    final mouse = await lift(tester, tile(0));
    await mouse.moveTo(tester.getCenter(album(2)));
    await tester.pump();
    expect(album(3), findsNothing);
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();
    await drop(tester, mouse, album(3));
    expect(log, ['Paris: p0', 'end']);
  });

  testWidgets('nearing the edge scrolls the albums', (tester) async {
    await pump(
      tester,
      albums: [for (var i = 1; i < 60; i++) AlbumItem(id: i, name: 'A$i')],
    );
    expect(album(50), findsNothing);
    final mouse = await lift(tester, tile(0));
    final list = tester.getRect(find.byType(DragEdgeScroll));
    await mouse.moveTo(list.bottomCenter - const Offset(0, 4));
    for (var i = 0; i < 400; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(album(59), findsOneWidget);
    await mouse.up();
    await tester.pumpAndSettle();
  });

  testWidgets('a phone-only photo stays put', (tester) async {
    await pump(tester);
    final mouse = await lift(tester, tile(5));
    await drop(tester, mouse, album(1));
    expect(log.where((line) => line.startsWith('Summer')), isEmpty);
  });

  testWidgets('a drag from the circle, or beside the photos, selects', (
    tester,
  ) async {
    await pump(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(tile(0)));
    await tester.pump();
    final circle = find.byKey(const ValueKey('photo_tile_check_p0'));
    await mouse.moveTo(tester.getCenter(circle));
    await mouse.down(tester.getCenter(circle));
    await mouse.moveTo(tester.getCenter(tile(1)));
    await tester.pump();
    await mouse.up();
    await tester.pumpAndSettle();
    expect(log, ['cover [0, 1]']);

    log.clear();
    // The empty cells after the last photo.
    await mouse.down(
      Offset(tester.getCenter(tile(3)).dx, tester.getCenter(tile(4)).dy),
    );
    await mouse.moveTo(tester.getCenter(tile(4)));
    await tester.pump();
    await mouse.up();
    await tester.pumpAndSettle();
    expect(log, ['cover [4]']);

    log.clear();
    await mouse.moveTo(tester.getCenter(tile(0)));
    await tester.pump();
    await tester.tap(circle);
    expect(log, ['select 0']);
  });

  testWidgets('in a custom order a drag moves inside and adds outside', (
    tester,
  ) async {
    await pump(tester, custom: true);
    await drop(tester, await lift(tester, tile(0)), tile(2));
    await drop(tester, await lift(tester, tile(0)), album(1));
    expect(log, ['move 0 to 2', 'end', 'Summer: p0', 'end']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  group('New album', () {
    final row = find.byKey(const ValueKey('album_sidebar_new_album'));
    final field = find.byKey(const ValueKey('album_sidebar_name'));

    Future<void> make(WidgetTester tester) async {
      await pump(tester);
      expect(row, findsNothing);
      await drop(tester, await lift(tester, tile(0)), row);
      expect(log, ['new: p0', 'end']);
      log.clear();
    }

    testWidgets('typing replaces the name, and Enter keeps it', (tester) async {
      await make(tester);
      final text = tester.widget<TextField>(field).controller!;
      expect(text.selection.textInside(text.text), 'New album');
      await tester.enterText(field, ' Garden ');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(log, ['named Garden']);
      expect(row, findsNothing);
    });

    testWidgets('a name it cannot have says why, and is not kept', (
      tester,
    ) async {
      await make(tester);
      await tester.enterText(field, 'Summer');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('Taken'), findsOneWidget);
      expect(log, isEmpty);
      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pumpAndSettle();
      expect(log, ['named New album']);
    });

    testWidgets('Escape keeps the name it has', (tester) async {
      await make(tester);
      await tester.enterText(field, 'Garden');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(log, ['named New album']);
    });
  });

  testWidgets('reduced motion lands at once', (tester) async {
    await pump(tester, reduceMotion: true);
    final mouse = await lift(tester, tile(0));
    await mouse.moveTo(tester.getCenter(album(1)));
    await tester.pump();
    await mouse.up();
    await tester.pump();
    expect(find.byType(TweenAnimationBuilder<double>), findsNothing);
    expect(log, ['Summer: p0', 'end']);
  });
}
