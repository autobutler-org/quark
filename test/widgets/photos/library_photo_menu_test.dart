import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/widgets/photos/library_photo_menu.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/tap_target_guidelines.dart' show setViewport;

/// #2276: a photo in the library has a menu from its button and a
/// right-click, while a long press still selects it.
void main() {
  const narrowViewport = Size(360, 640);
  const wideViewport = Size(1280, 800);
  const actions = [
    'add_to_album',
    'favorite',
    'download',
    'share',
    'copy',
    'duplicate',
    'delete',
  ];
  Finder action(String id) => find.byKey(ValueKey('library_photo_action_$id'));

  Future<void> pumpTile(
    WidgetTester tester, {
    required Size size,
    required List<String> events,
    bool isFavorite = false,
    String? copyUnavailableReason,
    bool heic = false,
    String? locationLabel,
    bool video = false,
    int stackCount = 0,
    bool stackExpanded = false,
    bool isPick = true,
    bool? inSharedLibrary,
  }) async {
    setViewport(tester, size);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: SizedBox.square(
                dimension: 120,
                child: PhotoGridTile(
                  item: PhotoItem(
                    id: 'p1',
                    name: 'beach.jpg',
                    isFavorite: isFavorite,
                  ),
                  thumbnailBuilder: (context, photo) =>
                      const ColoredBox(color: Colors.teal),
                  onTap: () => events.add('tap'),
                  onLongPress: () => events.add('select'),
                  longPressOpensMenu: false,
                  onMenu: (position) => LibraryPhotoMenu(
                    isFavorite: isFavorite,
                    onAddToAlbum: () => events.add('add_to_album'),
                    onToggleFavorite: () => events.add('favorite'),
                    onDownload: () => events.add('download'),
                    onShare: () => events.add('share'),
                    onCopy: video ? null : () => events.add('copy'),
                    copyUnavailableReason: copyUnavailableReason,
                    onDuplicate: video ? null : () => events.add('duplicate'),
                    onDelete: () => events.add('delete'),
                    inSharedLibrary: inSharedLibrary ?? false,
                    onToggleSharedLibrary: inSharedLibrary == null
                        ? null
                        : () => events.add('shared_library'),
                    otherFormatDownload: heic
                        ? (
                            label: 'Download as JPEG',
                            onSelected: () => events.add('download_jpeg'),
                          )
                        : null,
                    locationDownload: locationLabel == null
                        ? null
                        : (
                            label: locationLabel,
                            onSelected: () => events.add('download_location'),
                          ),
                    stackCount: stackCount,
                    stackExpanded: stackExpanded,
                    onToggleStack: () => events.add('toggle_stack'),
                    onChoosePick: isPick
                        ? null
                        : () => events.add('choose_pick'),
                    onSelectAllInStack: () => events.add('select_stack'),
                    onUnstack: () => events.add('unstack'),
                    onReviewDuplicates: () => events.add('review_duplicates'),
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

    testWidgets('every action is offered and runs its own ($label)', (
      tester,
    ) async {
      for (final id in actions) {
        final events = <String>[];
        await pumpTile(tester, size: size, events: events);

        await tester.tap(find.byKey(const ValueKey('photo_tile_menu_p1')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        for (final other in actions) {
          expect(action(other), findsOneWidget, reason: other);
        }

        await tester.tap(action(id));
        await tester.pumpAndSettle();
        expect(events, [id]);
      }
    });
  }

  testWidgets('a video leaves out Copy and Duplicate (#3428)', (tester) async {
    final events = <String>[];
    await pumpTile(tester, size: wideViewport, events: events, video: true);

    await tester.tap(find.byKey(const ValueKey('photo_tile_menu_p1')));
    await tester.pumpAndSettle();

    expect(action('copy'), findsNothing);
    expect(action('duplicate'), findsNothing);
    for (final id in ['add_to_album', 'favorite', 'download', 'delete']) {
      expect(action(id), findsOneWidget, reason: id);
    }
  });

  testWidgets('a favorite offers Unfavorite', (tester) async {
    await pumpTile(
      tester,
      size: wideViewport,
      events: <String>[],
      isFavorite: true,
    );

    await tester.tap(find.byKey(const ValueKey('photo_tile_menu_p1')));
    await tester.pumpAndSettle();

    expect(find.text('Unfavorite'), findsOneWidget);
    expect(find.text('Favorite'), findsNothing);
  });

  testWidgets('Copy and Duplicate read differently (#3436)', (tester) async {
    await pumpTile(tester, size: wideViewport, events: <String>[]);

    await tester.tap(find.byKey(const ValueKey('photo_tile_menu_p1')));
    await tester.pumpAndSettle();

    expect(find.text('Copy'), findsOneWidget);
    expect(find.text('Duplicate'), findsOneWidget);
    expect(find.text('Make a copy'), findsNothing);
  });

  testWidgets('Copy is disabled where the clipboard takes no image (#3436)', (
    tester,
  ) async {
    final events = <String>[];
    await pumpTile(
      tester,
      size: wideViewport,
      events: events,
      copyUnavailableReason: 'Clipboard unavailable — use HTTPS to enable',
    );

    await tester.tap(find.byKey(const ValueKey('photo_tile_menu_p1')));
    await tester.pumpAndSettle();
    await tester.tap(action('copy'), warnIfMissed: false);
    await tester.pumpAndSettle();

    expect(events, isEmpty);
  });

  testWidgets('a HEIC photo also offers the other format (#4188)', (
    tester,
  ) async {
    final events = <String>[];
    await pumpTile(tester, size: narrowViewport, events: events, heic: true);

    await tester.tap(find.byKey(const ValueKey('photo_tile_menu_p1')));
    await tester.pumpAndSettle();
    expect(find.text('Download as JPEG'), findsOneWidget);
    await tester.tap(action('download_other_format'));
    await tester.pumpAndSettle();

    expect(events, ['download_jpeg']);
  });

  // #4496: one download can go out with the other location choice, and the
  // menu says which.
  for (final (label, size) in [
    ('Download with location', narrowViewport),
    ('Download without location', wideViewport),
  ]) {
    testWidgets('offers "$label" beside Download', (tester) async {
      final events = <String>[];
      await pumpTile(tester, size: size, events: events, locationLabel: label);

      await tester.tap(find.byKey(const ValueKey('photo_tile_menu_p1')));
      await tester.pumpAndSettle();
      expect(find.text(label), findsOneWidget);
      await tester.tap(action('download_location'));
      await tester.pumpAndSettle();

      expect(events, ['download_location']);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('without a location choice there is no such entry (#4496)', (
    tester,
  ) async {
    await pumpTile(tester, size: narrowViewport, events: <String>[]);

    await tester.tap(find.byKey(const ValueKey('photo_tile_menu_p1')));
    await tester.pumpAndSettle();

    expect(action('download_location'), findsNothing);
  });

  testWidgets('any other photo does not (#4188)', (tester) async {
    await pumpTile(tester, size: narrowViewport, events: <String>[]);

    await tester.tap(find.byKey(const ValueKey('photo_tile_menu_p1')));
    await tester.pumpAndSettle();

    expect(action('download_other_format'), findsNothing);
  });

  for (final (inShared, label, size) in [
    (false, 'Add to shared library', narrowViewport),
    (true, 'Remove from shared library', wideViewport),
  ]) {
    testWidgets('offers "$label" while there is one (#4181)', (tester) async {
      final events = <String>[];
      await pumpTile(
        tester,
        size: size,
        events: events,
        inSharedLibrary: inShared,
      );

      await tester.tap(find.byKey(const ValueKey('photo_tile_menu_p1')));
      await tester.pumpAndSettle();
      expect(find.text(label), findsOneWidget);
      await tester.tap(action('shared_library'));
      await tester.pumpAndSettle();

      expect(events, ['shared_library']);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('without a shared library there is no such entry (#4181)', (
    tester,
  ) async {
    await pumpTile(tester, size: narrowViewport, events: <String>[]);

    await tester.tap(find.byKey(const ValueKey('photo_tile_menu_p1')));
    await tester.pumpAndSettle();

    expect(action('shared_library'), findsNothing);
  });

  group('a stack (#4184)', () {
    const stackActions = [
      'toggle_stack',
      'select_stack',
      'unstack',
      'review_duplicates',
    ];

    for (final size in [narrowViewport, wideViewport]) {
      final label = size == narrowViewport ? 'narrow' : 'wide';

      testWidgets('says the actions reach the photo shown, and offers the '
          "stack's own ($label)", (tester) async {
        for (final id in stackActions) {
          final events = <String>[];
          await pumpTile(tester, size: size, events: events, stackCount: 20);

          await tester.tap(find.byKey(const ValueKey('photo_tile_menu_p1')));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(
            find.text('Actions below are for the photo shown, not all 20'),
            findsOneWidget,
          );
          expect(find.text('Expand stack'), findsOneWidget);
          expect(action('choose_pick'), findsNothing);

          await tester.ensureVisible(action(id));
          await tester.tap(action(id));
          await tester.pumpAndSettle();
          expect(events, [id]);
        }
      });
    }

    testWidgets("an open stack's other photo can become its pick", (
      tester,
    ) async {
      final events = <String>[];
      await pumpTile(
        tester,
        size: wideViewport,
        events: events,
        stackCount: 2,
        stackExpanded: true,
        isPick: false,
      );

      await tester.tap(find.byKey(const ValueKey('photo_tile_menu_p1')));
      await tester.pumpAndSettle();
      expect(find.text('Collapse stack'), findsOneWidget);
      await tester.tap(action('choose_pick'));
      await tester.pumpAndSettle();

      expect(events, ['choose_pick']);
    });

    testWidgets('a photo in no stack has no stack entries', (tester) async {
      await pumpTile(tester, size: wideViewport, events: <String>[]);

      await tester.tap(find.byKey(const ValueKey('photo_tile_menu_p1')));
      await tester.pumpAndSettle();

      for (final id in [...stackActions, 'stack_note']) {
        expect(action(id), findsNothing, reason: id);
      }
    });
  });
}
