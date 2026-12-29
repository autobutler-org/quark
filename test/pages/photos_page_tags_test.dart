import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/controllers/albums_cache.dart';
import 'package:quark/controllers/photo_tags_controller.dart';
import 'package:quark/controllers/photos_controller.dart';
import 'package:quark/controllers/photos_list_cache.dart';
import 'package:quark/controllers/send_copy_controller.dart';
import 'package:quark/models/collection_rules.dart';
import 'package:quark/models/paginated_photos_response.dart' as wire;
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/photo_filter.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/models/photo_tag.dart';
import 'package:quark/pages/photos_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/demo_photos_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/photos/collection_dialog.dart';
import 'package:quark/widgets/photos/photo_tag_sheet.dart';
import 'package:quark/widgets/photos/photo_tags_manage_sheet.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/reconnecting_events.dart';
import '../support/tap_target_guidelines.dart';

/// #3567 on the Photos page (#4554): tagging one photo and many from the
/// selection bar, filtering by a tag, favorites and the file name search
/// together, and renaming and removing a tag from the filter's "Manage
/// tags", at a phone and a desktop width.
void main() {
  Finder tile(String name) =>
      find.byKey(ValueKey('photo_tile_sd1:camera/$name'));

  Finder key(String value) => find.byKey(ValueKey(value));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  Future<void> pumpPhotos(
    WidgetTester tester,
    _Library library,
    Size size, {
    String location = AppRoutes.photos,
  }) async {
    setViewport(tester, size);
    final router = GoRouter(
      initialLocation: location,
      routes: [
        GoRoute(
          path: AppRoutes.photos,
          builder: (context, state) => PhotosPage(
            album: state.uri.queryParameters[AppRoutes.photosAlbumParam],
            controller: library.controller(),
            photoTags: library.tagsController(),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await settle(tester);
  }

  /// Taps a selection bar action, through its More menu on a phone.
  Future<void> tapSelectionAction(WidgetTester tester, String action) async {
    final more = key('photo_selection_more');
    if (more.evaluate().isNotEmpty) {
      await tester.tap(more);
      await settle(tester);
    }
    await tester.tap(key(action));
    await settle(tester);
  }

  /// Opens the filter: the top bar's button, or a phone's Tools menu.
  Future<void> openFilter(WidgetTester tester) async {
    final menu = key('app_bar_bottom_menu');
    if (key('photos_filter').evaluate().isEmpty) {
      await tester.tap(menu);
      await settle(tester);
      await tester.tap(key('photos_menu_filter'));
    } else {
      await tester.tap(key('photos_filter'));
    }
    await settle(tester);
  }

  Future<void> closeSheet(WidgetTester tester) async {
    await tester.tap(key('quark_sheet_close'));
    await settle(tester);
  }

  Future<void> addTag(WidgetTester tester, String name) async {
    await tester.enterText(key('photo_tag_editor_field'), name);
    await settle(tester);
    await tester.tap(key('photo_tag_editor_add'));
    await settle(tester);
  }

  testWidgets('tags one photo from the selection bar', (tester) async {
    final library = _Library();
    await pumpPhotos(tester, library, wideViewport);

    await tester.tap(key('photos_select'));
    await settle(tester);
    await tester.tap(tile('beach.jpg'));
    await settle(tester);
    await tapSelectionAction(tester, 'photo_selection_tag');

    // One photo: the editor lists what it already carries.
    expect(tester.takeException(), isNull);
    expect(key('photo_tag_chip_1'), findsOneWidget);
    await addTag(tester, 'garden');

    final applied = library.applied.single;
    expect(applied.paths, ['camera/beach.jpg']);
    expect(applied.add, ['garden']);
    expect(applied.remove, isEmpty);
    expect(find.text('garden'), findsOneWidget);
    expect(key('photo_tag_chip_3'), findsOneWidget);
    expect(library.onPhoto['camera/beach.jpg'], {1, 3});
  });

  // #5898
  testWidgets('sends many photos at once from the selection bar on a phone', (
    tester,
  ) async {
    final shared = <ShareParams>[];
    downloadCopyToSend =
        (
          path, {
          serial,
          required fileName,
          format,
          abortTrigger,
          onProgress,
        }) async => SendableCopy(path: '/tmp/x/$fileName');
    shareThroughSystem = (params) async {
      shared.add(params);
      return const ShareResult('', ShareResultStatus.success);
    };
    addTearDown(() {
      downloadCopyToSend = FilesService.downloadForSending;
      shareThroughSystem = SharePlus.instance.share;
    });
    final library = _Library();
    await pumpPhotos(tester, library, narrowViewport);

    await tester.tap(key('photos_select'));
    await settle(tester);
    await tester.tap(tile('beach.jpg'));
    await tester.tap(tile('school.jpg'));
    await settle(tester);
    await tapSelectionAction(tester, 'photo_selection_share');

    expect(shared.single.files!.map((file) => file.path), [
      '/tmp/x/beach.jpg',
      '/tmp/x/school.jpg',
    ]);
    expect(find.text('Send 2 photos'), findsNothing);
  });

  testWidgets('tags many photos at once and takes a tag off', (tester) async {
    final library = _Library();
    await pumpPhotos(tester, library, wideViewport);

    await tester.tap(key('photos_select'));
    await settle(tester);
    await tester.tap(tile('beach.jpg'));
    await tester.tap(tile('school.jpg'));
    await settle(tester);
    await tapSelectionAction(tester, 'photo_selection_tag');

    expect(find.text('Tag 2 photos'), findsOneWidget);
    // An existing tag is suggested as the name is typed.
    await tester.enterText(key('photo_tag_editor_field'), 'sch');
    await settle(tester);
    await tester.tap(key('photo_tag_suggestion_2'));
    await settle(tester);

    expect(library.applied.single.paths, [
      'camera/beach.jpg',
      'camera/school.jpg',
    ]);
    expect(library.applied.single.add, ['school']);
    expect(library.onPhoto['camera/beach.jpg'], contains(2));

    await tester.tap(key('photo_tag_chip_remove_2'));
    await settle(tester);
    expect(library.applied.last.remove, [2]);
    expect(library.onPhoto['camera/beach.jpg'], isNot(contains(2)));
    expect(key('photo_tag_chip_2'), findsNothing);
  });

  testWidgets('filters by a tag, favorites and a search together', (
    tester,
  ) async {
    final library = _Library();
    await pumpPhotos(tester, library, wideViewport);
    expect(tile('beach.jpg'), findsOneWidget);
    expect(tile('beach2.jpg'), findsOneWidget);
    expect(tile('school.jpg'), findsOneWidget);

    await openFilter(tester);
    await tester.tap(key('photo_filter_picker_tag_1'));
    await settle(tester);
    await tester.tap(key('photo_filter_picker_favorites'));
    await settle(tester);
    await closeSheet(tester);

    // The file name search is the filter #3496's metadata filters join.
    await tester.tap(key('photos_search'));
    await settle(tester);
    await tester.enterText(key('photos_search_field'), 'beach');
    await settle(tester);

    expect(tester.takeException(), isNull);
    expect(
      library.filters.last,
      const PhotoFilter(favorites: true, tagIds: [1], q: 'beach'),
    );
    // beach.jpg is a favorite tagged beach; beach2.jpg is tagged but not
    // starred, and school.jpg matches neither.
    expect(tile('beach.jpg'), findsOneWidget);
    expect(tile('beach2.jpg'), findsNothing);
    expect(tile('school.jpg'), findsNothing);
    expect(key('photo_filter_favorites'), findsOneWidget);
    expect(key('photo_filter_tag:1'), findsOneWidget);
    // The chosen sort is kept.
    expect(library.sorts.toSet(), {PhotoSortField.taken});

    await tester.tap(key('photo_filter_clear_all'));
    await settle(tester);
    expect(library.filters.last, const PhotoFilter(q: 'beach'));
    expect(tile('beach2.jpg'), findsOneWidget);
    expect(key('photo_filter_favorites'), findsNothing);
  });

  testWidgets('renames and removes a tag from Manage tags', (tester) async {
    final library = _Library();
    await pumpPhotos(tester, library, wideViewport);

    await openFilter(tester);
    await tester.tap(key('photo_filter_picker_tag_1'));
    await settle(tester);
    await tester.tap(key('photo_filter_picker_manage'));
    await settle(tester);

    await tester.tap(key('photo_tag_rename_1'));
    await settle(tester);
    await tester.enterText(key('name_dialog_field'), 'seaside');
    await tester.tap(key('name_dialog_submit'));
    await settle(tester);

    expect(tester.takeException(), isNull);
    expect(library.renamed, [(1, 'seaside')]);
    expect(find.text('seaside'), findsWidgets);

    await tester.tap(key('photo_tag_remove_1'));
    await settle(tester);
    await tester.tap(key('photo_tag_remove_confirm'));
    await settle(tester);

    expect(library.deleted, [1]);
    expect(key('photo_tag_row_1'), findsNothing);
    // The removed tag no longer filters the grid.
    expect(library.filters.last, PhotoFilter.none);
    await tester.tap(key('quark_sheet_close').last);
    await settle(tester);
    await tester.tap(key('quark_sheet_close'));
    await settle(tester);
    expect(key('photo_filter_tag:1'), findsNothing);
    expect(tile('school.jpg'), findsOneWidget);
  });

  testWidgets('filters inside an album by a tag', (tester) async {
    final library = _Library();
    await pumpPhotos(
      tester,
      library,
      wideViewport,
      location: '${AppRoutes.photos}?${AppRoutes.photosAlbumParam}=7',
    );
    expect(tile('school.jpg'), findsOneWidget);

    await openFilter(tester);
    await tester.tap(key('photo_filter_picker_tag_2'));
    await settle(tester);
    await closeSheet(tester);

    expect(tester.takeException(), isNull);
    expect(library.albumFilters.last, const PhotoFilter(tagIds: [2]));
    expect(tile('school.jpg'), findsOneWidget);
    expect(tile('beach.jpg'), findsNothing);
    expect(key('photo_filter_tag:2'), findsOneWidget);
  });

  testWidgets('phone menus open photo tagging and tag filtering', (
    tester,
  ) async {
    final library = _Library();
    await pumpPhotos(tester, library, narrowViewport);

    await openFilter(tester);
    await tester.tap(key('photo_filter_picker_tag_1'));
    await settle(tester);
    await closeSheet(tester);
    expect(key('photo_filter_tag:1'), findsOneWidget);

    await tester.tap(key('photos_select'));
    await settle(tester);
    await tester.tap(tile('beach.jpg'));
    await settle(tester);
    await tapSelectionAction(tester, 'photo_selection_tag');
    expect(key('photo_tag_chip_1'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await pumpPhotos(
      tester,
      library,
      narrowViewport,
      location: '${AppRoutes.photos}?${AppRoutes.photosAlbumParam}=7',
    );
    expect(tile('school.jpg'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('active filter chips left-align with the grid', (tester) async {
    final library = _Library();
    await pumpPhotos(tester, library, wideViewport);

    await openFilter(tester);
    await tester.tap(key('photo_filter_picker_tag_1'));
    await settle(tester);
    await closeSheet(tester);

    expect(tester.getTopLeft(find.byType(PhotoFilterBar)).dx, 16.0);
  });

  testWidgets('rename failure keeps the dialog open with the error inline', (
    tester,
  ) async {
    final library = _Library()
      ..renameError = const ApiException(409, 'duplicate tag');
    await pumpPhotos(tester, library, wideViewport);

    await openFilter(tester);
    await tester.tap(key('photo_filter_picker_manage'));
    await settle(tester);

    await tester.tap(key('photo_tag_rename_1'));
    await settle(tester);
    await tester.enterText(key('name_dialog_field'), 'school');
    await tester.tap(key('name_dialog_submit'));
    await settle(tester);

    expect(find.byType(QuarkNameDialog), findsOneWidget);
    expect(find.text(Errors.photoTagNameTaken), findsOneWidget);
    final field = tester.widget<TextField>(key('name_dialog_field'));
    expect(field.controller?.text, 'school');
  });

  testWidgets('remove failure shows the error inline in the manage sheet', (
    tester,
  ) async {
    final library = _Library()
      ..deleteError = const ApiException(500, 'delete failed');
    await pumpPhotos(tester, library, wideViewport);

    await openFilter(tester);
    await tester.tap(key('photo_filter_picker_manage'));
    await settle(tester);

    await tester.tap(key('photo_tag_remove_1'));
    await settle(tester);
    await tester.tap(key('photo_tag_remove_confirm'));
    await settle(tester);

    final errorFinder = find.descendant(
      of: find.byType(PhotoTagsManageSheet),
      matching: key('photo_tags_manage_error'),
    );
    expect(errorFinder, findsOneWidget);
    expect(
      find.text('Your Quark ran into a problem. Try again.'),
      findsOneWidget,
    );
    expect(find.byType(SnackBar), findsNothing);

    // Starting another action clears the previous error.
    await tester.tap(key('photo_tag_rename_1'));
    await settle(tester);
    await tester.tap(key('name_dialog_cancel'));
    await settle(tester);
    expect(errorFinder, findsNothing);
  });

  testWidgets(
    'unreachable Quark with an active filter shows disconnected view',
    (tester) async {
      final library = _Library();
      await pumpPhotos(tester, library, wideViewport);

      await openFilter(tester);
      library.unreachable = true;
      await tester.tap(key('photo_filter_picker_tag_1'));
      await settle(tester);
      await closeSheet(tester);

      expect(find.byType(QuarkDisconnectedView), findsOneWidget);
      expect(find.text('No photos match these filters'), findsNothing);
    },
  );

  testWidgets(
    'dismissing PhotoTagSheet while apply is in flight still reports changed',
    (tester) async {
      setViewport(tester, wideViewport);
      final completer = Completer<PhotoTagsApplied>();
      final tags = PhotoTagsController(
        listTags: () async => const [PhotoTag(id: 1, name: 'beach', count: 1)],
        listTagsOnPhoto: (_) async => const [],
        applyTags: (photos, {add = const [], remove = const []}) =>
            completer.future,
      );
      addTearDown(tags.dispose);

      Future<bool>? sheetResult;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                key: const ValueKey('open_tag_sheet'),
                onPressed: () {
                  sheetResult = PhotoTagSheet.show(
                    context,
                    controller: tags,
                    photos: const [
                      (serial: 'sd1', relPath: 'camera/beach.jpg'),
                    ],
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(key('open_tag_sheet'));
      await settle(tester);

      await tester.enterText(key('photo_tag_editor_field'), 'garden');
      await settle(tester);
      await tester.tap(key('photo_tag_editor_add'));
      await tester.pump();

      // Dismiss while apply() is still in flight.
      await closeSheet(tester);

      completer.complete(
        const PhotoTagsApplied(
          tagged: 1,
          tags: [PhotoTag(id: 3, name: 'garden')],
        ),
      );
      await settle(tester);

      expect(tester.takeException(), isNull);
      expect(await sheetResult, isTrue);
    },
  );

  testWidgets('resync drops a remotely deleted tag from the active filter', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final events = ReconnectingEvents();
    await events.start();
    addTearDown(events.stop);

    final library = _Library();
    await pumpPhotos(tester, library, wideViewport);

    await openFilter(tester);
    await tester.tap(key('photo_filter_picker_tag_1'));
    await settle(tester);
    await closeSheet(tester);

    expect(key('photo_filter_tag:1'), findsOneWidget);
    expect(tile('school.jpg'), findsNothing);

    // Wait out the AutoRefreshMixin 1s debounce (uses wall clock).
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1100)),
    );

    // Tag 1 is deleted on another client while disconnected.
    library.tags.remove(1);
    await events.reconnect(tester);
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);

    expect(library.filters.last, PhotoFilter.none);
    expect(key('photo_filter_tag:1'), findsNothing);
    expect(tile('school.jpg'), findsOneWidget);
  });

  testWidgets(
    'editing a collection strips deleted tag ids once tags have loaded (#4541)',
    (tester) async {
      final library = _Library(
        tagCollectionRules: const CollectionRules(tags: [99]),
      );
      await pumpPhotos(tester, library, wideViewport);

      await tester.tap(key('album_menu_8'));
      await settle(tester);
      await tester.tap(key('album_action_edit_rules'));
      await settle(tester);

      expect(find.byType(CollectionDialog), findsOneWidget);
      await tester.tap(key('collection_save'));
      await settle(tester);

      expect(find.byType(CollectionDialog), findsOneWidget);
      expect(find.text(Errors.collectionNeedsRule), findsOneWidget);
      expect(library.savedRules, isEmpty);

      await tester.ensureVisible(key('collection_tag_1'));
      await tester.tap(key('collection_tag_1'));
      await settle(tester);
      await tester.tap(key('collection_save'));
      await settle(tester);

      expect(find.byType(CollectionDialog), findsNothing);
      expect(library.savedRules.single.$1, 8);
      expect(library.savedRules.single.$2.tags, [1]);
    },
  );

  testWidgets(
    'editing a collection keeps existing tag ids when tag loading fails (#4541)',
    (tester) async {
      final library = _Library(
        tagCollectionRules: const CollectionRules(tags: [1]),
        listTagsError: const ApiException(500, 'tags unavailable'),
      );
      await pumpPhotos(tester, library, wideViewport);

      await tester.tap(key('album_menu_8'));
      await settle(tester);
      await tester.tap(key('album_action_edit_rules'));
      await settle(tester);

      expect(find.byType(CollectionDialog), findsOneWidget);
      await tester.tap(key('collection_save'));
      await settle(tester);

      expect(find.byType(CollectionDialog), findsNothing);
      expect(library.savedRules.single.$1, 8);
      expect(library.savedRules.single.$2.tags, [1]);
    },
  );

  testWidgets(
    'photo_tags_changed refreshes an open tag-rule collection even before '
    'tags are loaded (#4541)',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final events = ReconnectingEvents();
      await events.start();
      addTearDown(events.stop);

      final library = _Library(
        tagCollectionRules: const CollectionRules(tags: [1]),
      );
      await pumpPhotos(
        tester,
        library,
        wideViewport,
        location: '${AppRoutes.photos}?${AppRoutes.photosAlbumParam}=8',
      );
      expect(tile('beach.jpg'), findsOneWidget);
      expect(tile('beach2.jpg'), findsOneWidget);
      expect(tile('school.jpg'), findsNothing);

      // Wait out the AutoRefreshMixin 1s debounce (uses wall clock).
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1100)),
      );

      library.onPhoto['camera/school.jpg']!.add(1);
      events.send('{"kind":"photo_tags_changed"}');
      await settle(tester);

      expect(tile('school.jpg'), findsOneWidget);
    },
  );

  testWidgets(
    'removing a tag from a photo inside a tag-rule collection refreshes the '
    'collection (#4541)',
    (tester) async {
      final library = _Library(
        tagCollectionRules: const CollectionRules(tags: [1]),
      );
      await pumpPhotos(
        tester,
        library,
        wideViewport,
        location: '${AppRoutes.photos}?${AppRoutes.photosAlbumParam}=8',
      );
      expect(tile('beach.jpg'), findsOneWidget);
      expect(tile('beach2.jpg'), findsOneWidget);

      // Wait out the AutoRefreshMixin 1s debounce (uses wall clock).
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1100)),
      );

      await tester.tap(key('photos_select'));
      await settle(tester);
      await tester.tap(tile('beach.jpg'));
      await settle(tester);
      await tapSelectionAction(tester, 'photo_selection_tag');

      await tester.tap(key('photo_tag_chip_remove_1'));
      await settle(tester);
      await closeSheet(tester);

      expect(tile('beach.jpg'), findsNothing);
      expect(tile('beach2.jpg'), findsOneWidget);
    },
  );

  testWidgets(
    'tagging outside a tag-rule collection refreshes sidebar counts (#4541)',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final events = ReconnectingEvents();
      await events.start();
      addTearDown(events.stop);

      final library = _Library(
        tagCollectionRules: const CollectionRules(tags: [1]),
      );
      await pumpPhotos(tester, library, wideViewport);

      expect(
        find.descendant(of: key('album_tile_8'), matching: find.text('2')),
        findsOneWidget,
      );

      await tester.tap(key('photos_select'));
      await settle(tester);
      await tester.tap(tile('school.jpg'));
      await settle(tester);
      await tapSelectionAction(tester, 'photo_selection_tag');
      await tester.enterText(key('photo_tag_editor_field'), 'bea');
      await settle(tester);
      await tester.tap(key('photo_tag_suggestion_1'));
      await settle(tester);
      await closeSheet(tester);

      expect(
        find.descendant(of: key('album_tile_8'), matching: find.text('3')),
        findsOneWidget,
      );

      library.onPhoto['camera/school.jpg']!.remove(1);
      events.send('{"kind":"photo_tags_changed"}');
      await settle(tester);

      expect(
        find.descendant(of: key('album_tile_8'), matching: find.text('2')),
        findsOneWidget,
      );
    },
  );
}

/// A Quark with three photos, two tags and one favorite, which tags and
/// filters the way the real one does.
class _Library {
  _Library({this.tagCollectionRules, this.listTagsError});

  CollectionRules? tagCollectionRules;
  Object? listTagsError;
  final names = const ['beach.jpg', 'beach2.jpg', 'school.jpg'];
  final favorites = {'camera/beach.jpg'};
  final tags = <int, String>{1: 'beach', 2: 'school'};
  final onPhoto = <String, Set<int>>{
    'camera/beach.jpg': {1},
    'camera/beach2.jpg': {1},
    'camera/school.jpg': {2},
  };
  int _nextId = 3;

  /// Every filter a listing of the library carried, in order.
  final List<PhotoFilter> filters = [];
  final List<PhotoSortField> sorts = [];

  /// Every filter a listing of the album carried, in order.
  final List<PhotoFilter> albumFilters = [];
  final List<({List<String> paths, List<String> add, List<int> remove})>
  applied = [];
  final List<(int, String)> renamed = [];
  final List<int> deleted = [];
  final List<(int, CollectionRules)> savedRules = [];
  Object? renameError;
  Object? deleteError;
  bool unreachable = false;

  PhotosController controller() => PhotosController(
    isWeb: true,
    listCache: PhotosListCache(scope: () => 'photos-tags'),
    albumsCache: AlbumsCache(scope: () => 'photos-tags'),
    activeHost: () => 'https://quark.local',
    searchDelay: Duration.zero,
    getPhotos:
        ({
          int offset = 0,
          int limit = 50,
          String? serial,
          PhotoSortField sort = PhotoSortField.added,
          PhotoSortOrder order = PhotoSortOrder.desc,
          PhotoFilter filter = PhotoFilter.none,
        }) async {
          filters.add(filter);
          sorts.add(sort);
          if (unreachable) throw http.ClientException('offline');
          final matched = _matching(filter);
          return wire.PaginatedPhotosResponse(
            photos: [
              for (final name in matched.skip(offset).take(limit))
                wire.PhotoItem(
                  relPath: 'camera/$name',
                  fileName: name,
                  size: 1,
                  mtime: 1,
                  serial: 'sd1',
                ),
            ],
            total: matched.length,
            offset: offset,
            limit: limit,
          );
        },
    listFavoriteKeys: () async => {for (final path in favorites) 'sd1:$path'},
    listAlbums: ({bool tree = false}) async => [
      PhotoAlbum(
        id: 7,
        name: 'Trips',
        createdAt: DateTime(2024),
        updatedAt: DateTime(2024),
        itemCount: names.length,
      ),
      if (tagCollectionRules case final rules?)
        PhotoAlbum(
          id: 8,
          name: 'Beach picks',
          rules: rules,
          createdAt: DateTime(2024),
          updatedAt: DateTime(2024),
          itemCount: _matchingCollection(rules, PhotoFilter.none).length,
        ),
    ],
    setCollectionRules: (id, rules) async {
      savedRules.add((id, rules));
      if (id == 8) tagCollectionRules = rules;
      return PhotoAlbum(
        id: id,
        name: 'Beach picks',
        rules: rules,
        createdAt: DateTime(2024),
        updatedAt: DateTime(2024),
        itemCount: _matchingCollection(rules, PhotoFilter.none).length,
      );
    },
    listCollectionExclusions: (_) async => const [],
    listAlbumItems:
        (
          albumId, {
          PhotoSortField sort = PhotoSortField.added,
          PhotoSortOrder order = PhotoSortOrder.desc,
          PhotoFilter filter = PhotoFilter.none,
        }) async {
          albumFilters.add(filter);
          final matched = albumId == 8 && tagCollectionRules != null
              ? _matchingCollection(tagCollectionRules!, filter)
              : _matching(filter);
          return [
            for (final (i, name) in matched.indexed)
              PhotoAlbumItem(
                id: i,
                albumId: albumId,
                deviceSerial: 'sd1',
                relPath: 'camera/$name',
                addedAt: DateTime(2024),
              ),
          ];
        },
    thumbnailUrl: (path, {String? serial, String? size}) => Uri(
      scheme: DemoPhotosService.assetScheme,
      path: '${DemoPhotosService.assetDir}/aurora.jpg',
    ),
  );

  /// The names [filter] lets through, as the Quark filters them.
  List<String> _matching(PhotoFilter filter) {
    final q = filter.q.trim().toLowerCase();
    return [
      for (final name in names)
        if (name.contains(q) &&
            (!filter.favorites || favorites.contains('camera/$name')) &&
            filter.tagIds.every(
              (id) => onPhoto['camera/$name']?.contains(id) ?? false,
            ))
          name,
    ];
  }

  /// The names matching a tag-rule collection and [filter].
  List<String> _matchingCollection(CollectionRules rules, PhotoFilter filter) =>
      [
        for (final name in _matching(filter))
          if (rules.tags.isEmpty ||
              rules.tags.any(
                (id) => onPhoto['camera/$name']?.contains(id) ?? false,
              ))
            name,
      ];

  int _count(int id) => onPhoto.values.where((ids) => ids.contains(id)).length;

  PhotoTagsController tagsController() => PhotoTagsController(
    listTags: () async {
      final error = listTagsError;
      if (error != null) throw error;
      return [
        for (final MapEntry(:key, :value) in tags.entries)
          PhotoTag(id: key, name: value, count: _count(key)),
      ];
    },
    applyTags: (photos, {add = const [], remove = const []}) async {
      applied.add((
        paths: [for (final photo in photos) photo.relPath],
        add: add,
        remove: remove,
      ));
      final added = <PhotoTag>[];
      for (final name in add) {
        final existing = tags.entries
            .where((e) => e.value.toLowerCase() == name.toLowerCase())
            .firstOrNull;
        final id = existing?.key ?? _nextId++;
        tags[id] = existing?.value ?? name;
        added.add(PhotoTag(id: id, name: tags[id]!));
      }
      for (final photo in photos) {
        final ids = onPhoto.putIfAbsent(photo.relPath, () => {});
        ids.removeAll(remove);
        ids.addAll(added.map((tag) => tag.id));
      }
      return PhotoTagsApplied(tagged: photos.length, tags: added);
    },
    renameTag: (id, name) async {
      final error = renameError;
      if (error != null) throw error;
      renamed.add((id, name));
      tags[id] = name;
      return PhotoTag(id: id, name: name);
    },
    deleteTag: (id) async {
      final error = deleteError;
      if (error != null) throw error;
      deleted.add(id);
      tags.remove(id);
      for (final ids in onPhoto.values) {
        ids.remove(id);
      }
    },
    listTagsOnPhoto: (photo) async => [
      for (final id in onPhoto[photo.relPath] ?? const <int>{})
        PhotoTagOnPhoto(id: id, name: tags[id]!, owner: 'me', mine: true),
    ],
  );
}
