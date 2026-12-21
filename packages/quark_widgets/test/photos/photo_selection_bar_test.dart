import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testWidgets('counts the selection and adds it to an album', (tester) async {
    final events = <String>[];
    await pumpAt(
      tester,
      PhotoSelectionBar(
        selectedCount: 3,
        onAddToAlbum: () => events.add('add'),
      ),
    );

    expect(find.text('3 photos selected'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('photo_selection_add_to_album')),
    );
    await tester.pump();

    expect(events, ['add']);
    expect(find.text('Cancel'), findsNothing);
  });

  testWidgets('keeps the action flush with the right edge', (tester) async {
    await pumpAt(
      tester,
      PhotoSelectionBar(selectedCount: 3, onAddToAlbum: () {}),
      size: wideViewport,
    );

    expect(
      tester
          .getRect(find.byKey(const ValueKey('photo_selection_add_to_album')))
          .right,
      closeTo(tester.getRect(find.byType(PhotoSelectionBar)).right - 16, 1),
    );
  });

  testWidgets('says "photo" for exactly one', (tester) async {
    await pumpAt(
      tester,
      PhotoSelectionBar(selectedCount: 1, onAddToAlbum: () {}),
      size: narrowViewport,
    );

    expect(find.text('1 photo selected'), findsOneWidget);
  });

  testWidgets('refuses to open the picker with nothing selected', (
    tester,
  ) async {
    var adds = 0;
    await pumpAt(
      tester,
      PhotoSelectionBar(selectedCount: 0, onAddToAlbum: () => adds++),
    );

    final button = tester.widget<FilledButton>(
      find.byKey(const ValueKey('photo_selection_add_to_album')),
    );
    expect(button.onPressed, isNull);
    expect(adds, 0);
  });

  group('actions on the selection (#4154)', () {
    const keys = [
      'photo_selection_slideshow',
      'photo_selection_favorite',
      'photo_selection_download',
      'photo_selection_save_to_phone',
      'photo_selection_export',
      'photo_selection_tag',
      'photo_selection_location',
      'photo_selection_adjust_date',
      'photo_selection_share',
      'photo_selection_copy',
      'photo_selection_collage',
      'photo_selection_animation',
      'photo_selection_archive',
      'photo_selection_private',
      'photo_selection_apply_preset',
      'photo_selection_paste_edits',
      'photo_selection_remove_from_album',
      'photo_selection_delete',
    ];

    PhotoSelectionBar bar(
      List<String> events, {
      int count = 3,
      bool allFavorites = false,
      String? reason,
    }) => PhotoSelectionBar(
      selectedCount: count,
      onAddToAlbum: () => events.add('add'),
      allFavorites: allFavorites,
      onSlideshow: () => events.add('slideshow'),
      onFavorite: () => events.add('favorite'),
      onDownload: () => events.add('download'),
      onSaveToPhone: () => events.add('save to phone'),
      onExport: () => events.add('export'),
      onTag: () => events.add('tag'),
      onLocation: () => events.add('location'),
      onAdjustDate: () => events.add('adjust date'),
      onShare: () => events.add('share'),
      onCopy: () => events.add('copy'),
      onCollage: () => events.add('collage'),
      onAnimation: () => events.add('animation'),
      onArchive: () => events.add('archive'),
      onPrivate: () => events.add('private'),
      onApplyPreset: () => events.add('apply preset'),
      onPasteEdits: () => events.add('paste edits'),
      onRemoveFromAlbum: () => events.add('remove'),
      onDelete: () => events.add('delete'),
      quarkOnlyDisabledReason: reason,
    );

    /// Taps the action keyed [key], through the More menu on a narrow bar.
    Future<void> tapAction(WidgetTester tester, String key) async {
      final more = find.byKey(const ValueKey('photo_selection_more'));
      if (more.evaluate().isNotEmpty) {
        await tester.tap(more);
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byKey(ValueKey(key)));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pumpAndSettle();
    }

    testBothViewports('every action reaches its callback', (
      tester,
      size,
    ) async {
      final events = <String>[];
      await pumpAt(tester, bar(events), size: size);

      for (final key in keys) {
        await tapAction(tester, key);
      }

      expect(events, [
        'slideshow',
        'favorite',
        'download',
        'save to phone',
        'export',
        'tag',
        'location',
        'adjust date',
        'share',
        'copy',
        'collage',
        'animation',
        'archive',
        'private',
        'apply preset',
        'paste edits',
        'remove',
        'delete',
      ]);
      expect(tester.takeException(), isNull);
    });

    testBothViewports('a phone keeps the count and Add to album in the row '
        'and the rest under More', (tester, size) async {
      await pumpAt(tester, bar([]), size: size);

      expect(find.text('3 photos selected'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('photo_selection_add_to_album')),
        findsOneWidget,
      );
      final narrow = size == narrowViewport;
      expect(
        find.byKey(const ValueKey('photo_selection_more')),
        narrow ? findsOneWidget : findsNothing,
      );
      for (final key in keys) {
        expect(
          find.byKey(ValueKey(key)),
          narrow ? findsNothing : findsOneWidget,
        );
      }
      if (narrow) expect(find.text('More'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testBothViewports('reads Unfavorite when every photo is a favorite', (
      tester,
      size,
    ) async {
      await pumpAt(tester, bar([], allFavorites: true), size: size);
      final more = find.byKey(const ValueKey('photo_selection_more'));
      if (more.evaluate().isNotEmpty) {
        await tester.tap(more);
        await tester.pumpAndSettle();
        expect(find.text('Unfavorite'), findsOneWidget);
      } else {
        expect(
          tester
              .widget<QuarkBarIconButton>(
                find.byKey(const ValueKey('photo_selection_favorite')),
              )
              .tooltip,
          'Unfavorite',
        );
      }
    });

    testBothViewports(
      'the shared library actions each run on their own (#4181)',
      (tester, size) async {
        final events = <String>[];
        await pumpAt(
          tester,
          PhotoSelectionBar(
            selectedCount: 2,
            onAddToSharedLibrary: () => events.add('add'),
            onRemoveFromSharedLibrary: () => events.add('remove'),
          ),
          size: size,
        );
        for (final action in ['add', 'remove']) {
          if (size == narrowViewport) {
            await tester.tap(
              find.byKey(const ValueKey('photo_selection_more')),
            );
            await tester.pumpAndSettle();
          }
          await tester.tap(
            find.byKey(ValueKey('photo_selection_shared_library_$action')),
          );
          await tester.pumpAndSettle();
        }

        expect(events, ['add', 'remove']);
        expect(tester.takeException(), isNull);
      },
    );

    testBothViewports('Download is labeled and downloads the selection once '
        '(#4195)', (tester, size) async {
      final events = <String>[];
      await pumpAt(
        tester,
        PhotoSelectionBar(
          selectedCount: 12,
          onAddToAlbum: () => events.add('add'),
          onDownload: () => events.add('download'),
        ),
        size: size,
      );

      if (size == wideViewport) {
        expect(
          tester
              .widget<QuarkBarIconButton>(
                find.byKey(const ValueKey('photo_selection_download')),
              )
              .tooltip,
          'Download',
        );
      } else {
        // A phone keeps it under More.
        await tester.tap(find.byKey(const ValueKey('photo_selection_more')));
        await tester.pumpAndSettle();
        expect(find.text('Download'), findsOneWidget);
      }
      await tester.tap(find.byKey(const ValueKey('photo_selection_download')));
      await tester.pumpAndSettle();

      expect(events, ['download']);
      expect(tester.takeException(), isNull);
    });

    testBothViewports('Cast shows the selection on a TV, and is off with a '
        'device photo in it (#4191)', (tester, size) async {
      final events = <String>[];
      Widget cast({String? reason}) => PhotoSelectionBar(
        selectedCount: 2,
        onCast: () => events.add('cast'),
        quarkOnlyDisabledReason: reason,
      );
      await pumpAt(tester, cast(), size: size);
      await tapAction(tester, 'photo_selection_cast');
      expect(events, ['cast']);

      await pumpAt(tester, cast(reason: 'On this phone'), size: size);
      if (size == wideViewport) {
        await tapAction(tester, 'photo_selection_cast');
      } else {
        expect(
          tester
              .widget<QuarkBarMenuButton>(find.byType(QuarkBarMenuButton))
              .enabled,
          isFalse,
        );
      }
      expect(events, ['cast']);
      expect(tester.takeException(), isNull);
    });

    testBothViewports('a device photo in the selection turns the Quark '
        'actions off and says why', (tester, size) async {
      final events = <String>[];
      const why = "Photos on this phone can't be changed on your Quark";
      await pumpAt(tester, bar(events, reason: why), size: size);

      if (size == narrowViewport) {
        final more = tester.widget<QuarkBarMenuButton>(
          find.byType(QuarkBarMenuButton),
        );
        // Slideshow still plays a phone photo, so the menu stays openable.
        expect(more.enabled, isTrue);
        await tester.tap(find.byKey(const ValueKey('photo_selection_more')));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<MenuItemButton>(
                find.byKey(const ValueKey('photo_selection_favorite')),
              )
              .onPressed,
          isNull,
        );
      } else {
        for (final key in keys) {
          if (key == 'photo_selection_slideshow') continue;
          final button = tester.widget<QuarkBarIconButton>(
            find.byKey(ValueKey(key)),
          );
          expect(button.onPressed, isNull, reason: key);
          expect(button.tooltip, why);
        }
        final slideshow = tester.widget<QuarkBarIconButton>(
          find.byKey(const ValueKey('photo_selection_slideshow')),
        );
        expect(slideshow.onPressed, isNotNull);
        expect(slideshow.tooltip, 'Slideshow');
      }
      await tester.tap(find.byKey(const ValueKey('photo_selection_slideshow')));
      await tester.pumpAndSettle();
      // Add to album says what it skipped, so it stays on.
      await tester.tap(
        find.byKey(const ValueKey('photo_selection_add_to_album')),
      );
      expect(events, ['slideshow', 'add']);
    });

    testWidgets('a null callback leaves its action out', (tester) async {
      await pumpAt(
        tester,
        PhotoSelectionBar(
          selectedCount: 2,
          onAddToAlbum: () {},
          onDelete: () {},
          onRemoveFromAlbum: () {},
          removeFromAlbumLabel: 'Remove from favorites',
        ),
      );

      expect(find.byKey(const ValueKey('photo_selection_share')), findsNothing);
      expect(
        tester
            .widget<QuarkBarIconButton>(
              find.byKey(const ValueKey('photo_selection_remove_from_album')),
            )
            .tooltip,
        'Remove from favorites',
      );
    });
  });

  group('archive and private (#4487)', () {
    /// The label of the action keyed [key]: its menu text on a narrow bar,
    /// its tooltip on a wide one.
    Future<String?> labelOf(WidgetTester tester, String key) async {
      final more = find.byKey(const ValueKey('photo_selection_more'));
      if (more.evaluate().isNotEmpty) {
        await tester.tap(more);
        await tester.pumpAndSettle();
        final item = tester.widget<MenuItemButton>(find.byKey(ValueKey(key)));
        return (item.child! as Text).data;
      }
      return tester
          .widget<QuarkBarIconButton>(find.byKey(ValueKey(key)))
          .tooltip;
    }

    testBothViewports('reads Archive and Move to private on the library', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        PhotoSelectionBar(
          selectedCount: 2,
          onAddToAlbum: () {},
          onArchive: () {},
          onPrivate: () {},
        ),
        size: size,
      );

      expect(await labelOf(tester, 'photo_selection_archive'), 'Archive');
      if (size == narrowViewport) {
        await tester.tapAt(Offset.zero);
        await tester.pumpAndSettle();
      }
      expect(
        await labelOf(tester, 'photo_selection_private'),
        'Move to private',
      );
      expect(tester.takeException(), isNull);
    });

    testBothViewports('reads Unarchive and Remove from private once marked', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        PhotoSelectionBar(
          selectedCount: 2,
          archived: true,
          inPrivate: true,
          onArchive: () {},
          onPrivate: () {},
        ),
        size: size,
      );

      expect(await labelOf(tester, 'photo_selection_archive'), 'Unarchive');
      if (size == narrowViewport) {
        await tester.tapAt(Offset.zero);
        await tester.pumpAndSettle();
      }
      expect(
        await labelOf(tester, 'photo_selection_private'),
        'Remove from private',
      );
      expect(tester.takeException(), isNull);
    });

    testBothViewports('leaves Add to album out when it has no callback', (
      tester,
      size,
    ) async {
      final events = <String>[];
      await pumpAt(
        tester,
        PhotoSelectionBar(
          selectedCount: 1,
          inPrivate: true,
          onPrivate: () => events.add('private'),
        ),
        size: size,
      );

      expect(
        find.byKey(const ValueKey('photo_selection_add_to_album')),
        findsNothing,
      );
      final more = find.byKey(const ValueKey('photo_selection_more'));
      if (more.evaluate().isNotEmpty) {
        await tester.tap(more);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byKey(const ValueKey('photo_selection_private')));
      await tester.pumpAndSettle();
      expect(events, ['private']);
      expect(tester.takeException(), isNull);
    });
  });
}
