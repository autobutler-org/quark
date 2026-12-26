import 'dart:ui' show SemanticsAction, Tristate;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/keyboard.dart';
import '../support/pump.dart';

void main() {
  Future<void> pumpTile(
    WidgetTester tester, {
    Size size = wideViewport,
    PhotoItem item = const PhotoItem(id: 'p1', name: 'beach.jpg'),
    bool isSelected = false,
    bool selectionMode = false,
    List<String>? events,
    bool withDoubleTap = false,
    bool withMenu = false,
    bool longPressOpensMenu = true,
    bool withStackTap = false,
  }) {
    void record(String e) => events?.add(e);
    return pumpAt(
      tester,
      Center(
        child: SizedBox.square(
          dimension: 120,
          child: PhotoGridTile(
            item: item,
            isSelected: isSelected,
            selectionMode: selectionMode,
            thumbnailBuilder: (context, photo) =>
                ColoredBox(color: Colors.teal, child: Text(photo.name)),
            onTap: () => record('tap'),
            onLongPress: () => record('long'),
            onDoubleTap: withDoubleTap ? () => record('double') : null,
            onMenu: withMenu ? (_) => record('menu') : null,
            longPressOpensMenu: longPressOpensMenu,
            onStackTap: withStackTap ? () => record('stack') : null,
          ),
        ),
      ),
      size: size,
    );
  }

  testBothViewports('renders the thumbnail and reports tap and long press', (
    tester,
    size,
  ) async {
    final events = <String>[];
    await pumpTile(tester, size: size, events: events);

    expect(find.text('beach.jpg'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('photo_tile_p1')));
    await tester.longPress(find.byKey(const ValueKey('photo_tile_p1')));
    await tester.pump();

    expect(events, ['tap', 'long']);
  });

  testWidgets('has no menu button without onMenu', (tester) async {
    await pumpTile(tester);

    expect(find.byKey(const ValueKey('photo_tile_menu_p1')), findsNothing);
  });

  testWidgets('opens the menu from its button, a right-click and a '
      'long press', (tester) async {
    final events = <String>[];
    await pumpTile(tester, events: events, withMenu: true);

    await tester.tap(find.byKey(const ValueKey('photo_tile_menu_p1')));
    await tester.tap(
      find.byKey(const ValueKey('photo_tile_p1')),
      buttons: kSecondaryButton,
    );
    await tester.longPress(find.byKey(const ValueKey('photo_tile_p1')));
    await tester.pump();

    // The long press opened the menu rather than reporting onLongPress.
    expect(events, ['menu', 'menu', 'menu']);
  });

  testWidgets('can keep the long press for selection (#2276)', (tester) async {
    final events = <String>[];
    await pumpTile(
      tester,
      events: events,
      withMenu: true,
      longPressOpensMenu: false,
    );

    await tester.tap(find.byKey(const ValueKey('photo_tile_menu_p1')));
    await tester.tap(
      find.byKey(const ValueKey('photo_tile_p1')),
      buttons: kSecondaryButton,
    );
    await tester.longPress(find.byKey(const ValueKey('photo_tile_p1')));
    await tester.pump();

    expect(events, ['menu', 'menu', 'long']);
  });

  testBothViewports('gives the menu button a 40-pixel target', (
    tester,
    size,
  ) async {
    await pumpTile(tester, size: size, withMenu: true);

    final target = tester.getSize(
      find.byKey(const ValueKey('photo_tile_menu_p1')),
    );
    expect(target.width, greaterThanOrEqualTo(40));
    expect(target.height, greaterThanOrEqualTo(40));
  });

  testBothViewports('tucks a small menu disc into the top right corner', (
    tester,
    size,
  ) async {
    await pumpTile(tester, size: size, withMenu: true);

    final tile = tester.getRect(find.byKey(const ValueKey('photo_tile_p1')));
    final glyph = tester.getRect(
      find.descendant(
        of: find.byKey(const ValueKey('photo_tile_menu_p1')),
        matching: find.byIcon(QuarkIcons.more_vert),
      ),
    );
    const reach = PhotoGridTile.menuDiscInset + PhotoGridTile.menuDiscSize / 2;
    expect(tile.right - glyph.center.dx, reach);
    expect(glyph.center.dy - tile.top, reach);
    expect(glyph.width, PhotoGridTile.menuDiscSize);
    expect(reach + PhotoGridTile.menuDiscSize / 2, lessThan(tile.width / 4));
  });

  testWidgets('reports a double tap when one is offered', (tester) async {
    final events = <String>[];
    await pumpTile(tester, events: events, withDoubleTap: true);

    final tile = find.byKey(const ValueKey('photo_tile_p1'));
    await tester.tap(tile);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(tile);
    await tester.pumpAndSettle();

    expect(events, ['double']);
  });

  testWidgets('draws the star and live badge outside selection mode', (
    tester,
  ) async {
    await pumpTile(
      tester,
      item: const PhotoItem(
        id: 'p1',
        name: 'beach.jpg',
        hasLiveVideo: true,
        isFavorite: true,
      ),
    );

    expect(find.byIcon(QuarkIcons.star), findsOneWidget);
    expect(find.byType(LiveBadge), findsOneWidget);
    expect(find.byKey(const ValueKey('photo_tile_check_p1')), findsNothing);
  });

  testBothViewports('a shared library photo is marked and named so (#4181)', (
    tester,
    size,
  ) async {
    await pumpTile(tester, size: size);
    expect(find.byType(SharedLibraryBadge), findsNothing);

    await pumpTile(
      tester,
      size: size,
      withMenu: true,
      item: const PhotoItem(
        id: 'p1',
        name: 'beach.jpg',
        isFavorite: true,
        inSharedLibrary: true,
      ),
    );
    final handle = tester.ensureSemantics();

    final badge = tester.getRect(find.byType(SharedLibraryBadge));
    final star = tester.getRect(find.byIcon(QuarkIcons.star));
    expect(badge.overlaps(star), isFalse);
    expect(tester.takeException(), isNull);
    expect(
      tester.getSemantics(find.byKey(const ValueKey('photo_tile_p1'))).label,
      contains('In the shared library'),
    );
    handle.dispose();
  });

  testWidgets('a video carries its length and says it is a video (#3428)', (
    tester,
  ) async {
    await pumpTile(
      tester,
      item: const PhotoItem(
        id: 'p1',
        name: 'clip.mp4',
        isVideo: true,
        duration: Duration(seconds: 42),
      ),
    );
    final handle = tester.ensureSemantics();

    expect(find.byType(VideoBadge), findsOneWidget);
    expect(find.text('0:42'), findsOneWidget);
    expect(find.byType(LiveBadge), findsNothing);
    final node = tester.getSemantics(
      find.byKey(const ValueKey('photo_tile_p1')),
    );
    expect(node.label, contains('clip.mp4'));
    expect(node.label, contains('Video'));
    handle.dispose();
  });

  group('a panorama or a 360 photo (#4505)', () {
    void expectApart(WidgetTester tester, Finder a, Finder b) {
      final overlap = tester.getRect(a).intersect(tester.getRect(b));
      expect(
        overlap.width <= 0 || overlap.height <= 0,
        isTrue,
        reason: '$a overlaps $b',
      );
    }

    final badge = find.byType(PanoramaBadge);

    testBothViewports('is marked clear of every other badge', (
      tester,
      size,
    ) async {
      await pumpTile(
        tester,
        size: size,
        withMenu: true,
        withStackTap: true,
        item: const PhotoItem(
          id: 'p1',
          name: 'ridge.jpg',
          hasLiveVideo: true,
          isFavorite: true,
          stackCount: 3,
          stackKind: PhotoStackKind.burst,
          projection: PanoramaKind.panorama,
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.text('PANO'), findsOneWidget);
      expectApart(tester, badge, find.byType(LiveBadge));
      expectApart(tester, badge, find.byIcon(QuarkIcons.star));
      expectApart(tester, badge, find.byType(StackBadge));
      expectApart(
        tester,
        badge,
        find.byKey(const ValueKey('photo_tile_menu_p1')),
      );
    });

    testBothViewports('stays clear of the selection checkbox', (
      tester,
      size,
    ) async {
      await pumpTile(
        tester,
        size: size,
        selectionMode: true,
        item: const PhotoItem(
          id: 'p1',
          name: 'ridge.jpg',
          hasLiveVideo: true,
          projection: PanoramaKind.sphere,
        ),
      );

      expect(find.text('360°'), findsOneWidget);
      expectApart(
        tester,
        badge,
        find.byKey(const ValueKey('photo_tile_check_p1')),
      );
    });

    testWidgets('says what it is', (tester) async {
      await pumpTile(
        tester,
        item: const PhotoItem(
          id: 'p1',
          name: 'yard.jpg',
          projection: PanoramaKind.sphere,
        ),
      );
      final handle = tester.ensureSemantics();

      final node = tester.getSemantics(
        find.byKey(const ValueKey('photo_tile_p1')),
      );
      expect(node.label, startsWith('360 photo, yard.jpg'));
      expect(node.label, isNot(contains('360°')));
      handle.dispose();
    });

    testWidgets('a flat photo carries no chip', (tester) async {
      await pumpTile(tester);

      expect(badge, findsNothing);
    });
  });

  testWidgets('a photo has no video badge', (tester) async {
    await pumpTile(tester);

    expect(find.byType(VideoBadge), findsNothing);
  });

  testWidgets('selection mode hides the star and shows a checkbox', (
    tester,
  ) async {
    await pumpTile(
      tester,
      selectionMode: true,
      item: const PhotoItem(id: 'p1', name: 'beach.jpg', isFavorite: true),
    );

    expect(find.byIcon(QuarkIcons.star), findsNothing);
    expect(find.byKey(const ValueKey('photo_tile_check_p1')), findsOneWidget);
    expect(find.byIcon(QuarkIcons.check), findsNothing);
  });

  testBothViewports('a selected tile fills its checkbox', (tester, size) async {
    await pumpTile(tester, size: size, selectionMode: true, isSelected: true);

    expect(find.byIcon(QuarkIcons.check), findsOneWidget);
    // The check sits on the accent, so it is the accent's foreground: white
    // on the dark-mode blue was 2.77:1 (#2523).
    final check = tester.widget<Icon>(find.byIcon(QuarkIcons.check));
    expect(check.color, QuarkTokens.dark.primaryForeground);
    expect(
      contrastRatio(check.color!, QuarkTokens.dark.primary),
      greaterThanOrEqualTo(4.5),
    );
  });

  testBothViewports('reads as a button named for the photo', (
    tester,
    size,
  ) async {
    await pumpTile(tester, size: size, withMenu: true);
    final handle = tester.ensureSemantics();

    final node = tester.getSemantics(
      find.byKey(const ValueKey('photo_tile_p1')),
    );
    expect(node.label, contains('beach.jpg'));
    expect(node.flagsCollection.isButton, isTrue);
    expect(
      tester.getSize(find.byKey(const ValueKey('photo_tile_menu_p1'))),
      const Size.square(48),
    );
    handle.dispose();
    await expectTapTargetGuidelines(tester);
  });

  testWidgets('says whether it is selected while selecting', (tester) async {
    await pumpTile(tester, selectionMode: true, isSelected: true);
    final handle = tester.ensureSemantics();

    expect(
      tester
          .getSemantics(find.byKey(const ValueKey('photo_tile_p1')))
          .flagsCollection
          .isSelected,
      Tristate.isTrue,
    );
    handle.dispose();
  });

  // #2604: the tile was a bare gesture detector a keyboard could not reach.
  testWidgets('opens from the keyboard and shows where focus is', (
    tester,
  ) async {
    final events = <String>[];
    await pumpTile(tester, events: events, withMenu: true);

    final tile = find.byKey(const ValueKey('photo_tile_p1'));
    await tabTo(tester, tile);
    expect(findFocusRing(tile), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    expect(events, ['tap']);
  });

  testBothViewports('with a menu it is still one labeled button', (
    tester,
    size,
  ) async {
    final events = <String>[];
    await pumpTile(tester, size: size, events: events, withMenu: true);
    final handle = tester.ensureSemantics();

    final node = tester.getSemantics(
      find.byKey(const ValueKey('photo_tile_p1')),
    );
    // The test thumbnail's own caption merges in after the tile's name.
    expect(node.label, startsWith('beach.jpg'));
    expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    expect(
      node.getSemanticsData().hasAction(SemanticsAction.longPress),
      isTrue,
    );
    tester.semantics.longPress(find.semantics.byLabel(RegExp('^beach')));
    expect(events, ['menu']);
    handle.dispose();
    await expectTapTargetGuidelines(tester);
  });

  group('a stack (#4184)', () {
    const burst = PhotoItem(
      id: 'p1',
      name: 'IMG_0001.JPG',
      stackCount: 15,
      stackKind: PhotoStackKind.burst,
    );
    const pair = PhotoItem(
      id: 'p1',
      name: 'DSC_0412.JPG',
      stackCount: 2,
      stackKind: PhotoStackKind.raw,
    );

    testBothViewports('a burst shows its count and opens from its badge', (
      tester,
      size,
    ) async {
      final events = <String>[];
      await pumpTile(
        tester,
        size: size,
        item: burst,
        events: events,
        withStackTap: true,
      );

      expect(find.text('15'), findsOneWidget);
      expect(find.byIcon(QuarkIcons.photo_stack), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const ValueKey('photo_tile_stack_p1')));
      await tester.pump();

      // The badge opens the stack; it does not also open the photo.
      expect(events, ['stack']);
    });

    testBothViewports('a RAW+JPEG pair reads RAW', (tester, size) async {
      await pumpTile(tester, size: size, item: pair, withStackTap: true);

      expect(find.text('RAW'), findsOneWidget);
      expect(find.text('2'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testBothViewports('an open stack offers to fold it up', (
      tester,
      size,
    ) async {
      await pumpTile(
        tester,
        size: size,
        item: const PhotoItem(
          id: 'p1',
          name: 'DSC_0412.NEF',
          stackCount: 2,
          stackKind: PhotoStackKind.raw,
          stackExpanded: true,
        ),
        withStackTap: true,
      );

      expect(find.byIcon(QuarkIcons.unfold_less), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      expect(find.byTooltip('Collapse stack'), findsOneWidget);
    });

    testWidgets('a screen reader hears the stack before the name', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await pumpTile(tester, item: burst, withStackTap: true);

      expect(
        tester.getSemantics(find.byKey(const ValueKey('photo_tile_p1'))).label,
        startsWith('Stack of 15 photos, IMG_0001.JPG'),
      );
      expect(
        find.bySemanticsLabel('Stack of 15 photos, expand'),
        findsOneWidget,
      );
      handle.dispose();
    });

    testWidgets('a photo in no stack has no badge', (tester) async {
      await pumpTile(tester, withStackTap: true);

      expect(find.byKey(const ValueKey('photo_tile_stack_p1')), findsNothing);
    });
  });
}
