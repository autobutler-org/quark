import 'dart:async';
import 'dart:convert';
import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/book_reader_controller.dart';
import 'package:quark/controllers/feeds_controller.dart';
import 'package:quark/controllers/file_tree_controller.dart';
import 'package:quark/models/book_manifest.dart';
import 'package:quark/models/book_search_page.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/playback_position.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/pages/book_reader_page.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/pages/video_viewer_page.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/quark_widget.dart';
import 'package:quark/widgets/feeds/feeds_layout.dart';
import 'package:quark/widgets/file_browser/file_tree/file_browser_split_view.dart';
import 'package:quark/widgets/video_viewer/player_controls.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import '../support/fake_video_player_platform.dart';
import '../support/pump.dart';

const Size _duoLandscape = Size(951, 669);
const Size _duoPortrait = Size(669, 951);
const Rect _verticalHinge = Rect.fromLTRB(467, 0, 484, 669);
const Rect _horizontalHinge = Rect.fromLTRB(0, 467, 669, 484);

final Uint8List _solidPng = Uint8List.fromList(
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAT0lEQVR42u3P'
    'QQkAAAgEsIttCIMZywi+hcEKLNXzWgQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE'
    'BAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQELgvWNcGlSbHPawAAAABJRU5ErkJg'
    'gg==',
  ),
);

List<QuarkDocumentBlock> _bookChapter(int index) => [
  QuarkDocumentHeading(
    level: 1,
    runs: [QuarkDocumentRun(text: 'Chapter ${index + 1}')],
    characters: 9,
  ),
  for (var i = 0; i < 16; i++)
    QuarkDocumentParagraph(
      runs: [
        QuarkDocumentRun(
          text:
              'Paragraph $i of chapter ${index + 1} with enough words to fill '
              'more than one column when laid out across two pages.',
        ),
      ],
      characters: 108,
    ),
];

void main() {
  late VideoPlayerPlatform originalVideoPlatform;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    originalVideoPlatform = VideoPlayerPlatform.instance;
  });

  tearDown(() => VideoPlayerPlatform.instance = originalVideoPlatform);

  TransitionBuilder withFeatures(List<DisplayFeature> features) =>
      (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(displayFeatures: features),
        child: child!,
      );

  group('Split layouts align pane boundaries to a vertical hinge (#6047)', () {
    testWidgets('FileBrowserSplitView aligns tree and viewer around hinge', (
      tester,
    ) async {
      final tree = FileTreeController(fetchFiles: (_, {serials}) async => []);
      addTearDown(tree.dispose);

      await pumpApp(
        tester,
        FileBrowserSplitView(
          controller: tree,
          rootLabel: 'Files',
          sidebarWidth: QuarkSplitView.defaultSidebarWidth,
          isSidebarCollapsed: false,
          onSidebarWidthChanged: (_) {},
          onSidebarCollapsedChanged: (_) {},
          isInitialLoad: false,
          isAdmin: false,
          extractingPaths: const {},
          onToggleFolder: (_) {},
          onSelectFile: (_) {},
          onDispatchMenuAction: (_, _, _) {},
          onRetryRoot: () {},
          onOpenFullPage: (_) {},
        ),
        size: _duoLandscape,
        scaffold: true,
        builder: withFeatures(const [
          DisplayFeature(
            bounds: _verticalHinge,
            type: DisplayFeatureType.hinge,
            state: DisplayFeatureState.postureFlat,
          ),
        ]),
      );

      final treeRect = tester.getRect(
        find.byKey(const ValueKey('file_tree_sidebar')),
      );
      expect(treeRect.right, lessThanOrEqualTo(_verticalHinge.left));
      expect(tester.takeException(), isNull);
    });

    testWidgets('FeedsLayout aligns panes so no pane crosses vertical hinge', (
      tester,
    ) async {
      await pumpApp(
        tester,
        FeedsLayout(
          narrowPane: FeedNarrowPane.library,
          libraryWidth: 256,
          entriesWidth: 340,
          isSidebarCollapsed: false,
          onLibraryWidthChanged: (_) {},
          onEntriesWidthChanged: (_) {},
          onSidebarCollapsedChanged: (_) {},
          onBackToEntries: () {},
          onBackToLibrary: () {},
          library: const SizedBox.expand(key: ValueKey('feed_library')),
          entries: const SizedBox.expand(key: ValueKey('feed_entries')),
          article: const SizedBox.expand(key: ValueKey('feed_article')),
        ),
        size: _duoLandscape,
        scaffold: true,
        builder: withFeatures(const [
          DisplayFeature(
            bounds: _verticalHinge,
            type: DisplayFeatureType.hinge,
            state: DisplayFeatureState.postureFlat,
          ),
        ]),
      );

      for (final key in const [
        ValueKey('feed_library'),
        ValueKey('feed_entries'),
        ValueKey('feed_article'),
      ]) {
        final rect = tester.getRect(find.byKey(key));
        expect(rect.overlaps(_verticalHinge), isFalse, reason: '$key');
      }
      expect(
        tester.getRect(find.byKey(const ValueKey('feed_article'))).left,
        greaterThanOrEqualTo(_verticalHinge.right),
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('QuarkWidget.showDialog avoids hinges (#6047)', () {
    testWidgets('avoids a zero-width vertical hinge and tabletop fold', (
      tester,
    ) async {
      const zeroWidthHinge = Rect.fromLTRB(475.5, 0, 475.5, 669);
      await pumpApp(
        tester,
        Builder(
          builder: (context) => TextButton(
            key: const ValueKey('open_dialog'),
            onPressed: () => QuarkWidget.showDialog<void>(
              context,
              builder: (ctx) => QuarkWidget.alertDialog(
                key: const ValueKey('test_alert'),
                title: const Text('Rename folder'),
                content: const Text('Pick a new name.'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    child: const Text('Close'),
                  ),
                ],
              ),
            ),
            child: const Text('Open'),
          ),
        ),
        size: _duoLandscape,
        scaffold: true,
        builder: withFeatures(const [
          DisplayFeature(
            bounds: zeroWidthHinge,
            type: DisplayFeatureType.hinge,
            state: DisplayFeatureState.postureFlat,
          ),
        ]),
      );

      await tester.tap(find.byKey(const ValueKey('open_dialog')));
      await tester.pumpAndSettle();
      final alertRect = tester.getRect(
        find.byKey(const ValueKey('test_alert')),
      );
      expect(alertRect.right, lessThanOrEqualTo(zeroWidthHinge.left));
    });

    testWidgets(
      'iOS Cupertino dialog avoids vertical hinge without double pad',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        await pumpApp(
          tester,
          Builder(
            builder: (context) => TextButton(
              key: const ValueKey('open_ios_dialog'),
              onPressed: () => QuarkWidget.showDialog<void>(
                context,
                builder: (ctx) => QuarkWidget.alertDialog(
                  key: const ValueKey('ios_alert'),
                  title: const Text('Delete item?'),
                  content: const Text('Moves item to Trash.'),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      child: const Text('Cancel'),
                    ),
                  ],
                ),
              ),
              child: const Text('Open'),
            ),
          ),
          size: _duoLandscape,
          scaffold: true,
          builder: withFeatures(const [
            DisplayFeature(
              bounds: _verticalHinge,
              type: DisplayFeatureType.hinge,
              state: DisplayFeatureState.postureHalfOpened,
            ),
          ]),
        );

        await tester.tap(find.byKey(const ValueKey('open_ios_dialog')));
        await tester.pumpAndSettle();
        final alertRect = tester.getRect(
          find.byKey(const ValueKey('ios_alert')),
        );
        expect(alertRect.left, greaterThanOrEqualTo(0));
        expect(alertRect.right, lessThanOrEqualTo(_verticalHinge.left));
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('ImageViewerPage avoids vertical and tabletop hinges (#6047)', () {
    testWidgets('vertical hinge keeps bar buttons, photo and sidebar clear', (
      tester,
    ) async {
      await pumpApp(
        tester,
        ImageViewerPage(
          bytes: _solidPng,
          name: 'duo.jpg',
          initialIndex: 0,
          imageCount: 3,
          relPath: 'photos/duo.jpg',
          onLoadImage: (i) async => (_solidPng, 'p$i.jpg', null, null),
          getPhotoMetadata: (_, {serial}) => Completer<Never>().future,
        ),
        size: _duoLandscape,
        builder: withFeatures(const [
          DisplayFeature(
            bounds: _verticalHinge,
            type: DisplayFeatureType.hinge,
            state: DisplayFeatureState.postureHalfOpened,
          ),
        ]),
      );
      await tester.pump();

      final photoRect = tester.getRect(
        find.byKey(const ValueKey('image_viewer_photo')),
      );
      final sidebarRect = tester.getRect(
        find.byKey(const ValueKey('resizable_pane_photo_viewer')),
      );
      expect(photoRect.right, lessThanOrEqualTo(_verticalHinge.left));
      expect(sidebarRect.left, greaterThanOrEqualTo(_verticalHinge.right));

      for (final buttonKey in const [
        ValueKey('image_viewer_close'),
        ValueKey('image_viewer_previous'),
        ValueKey('image_viewer_next'),
        ValueKey('image_viewer_favorite'),
        ValueKey('image_viewer_rotate'),
        ValueKey('image_viewer_edit'),
        ValueKey('image_viewer_download'),
        ValueKey('image_viewer_info'),
        ValueKey('image_viewer_more'),
        ValueKey('image_viewer_shortcuts'),
      ]) {
        final rect = tester.getRect(find.byKey(buttonKey));
        expect(rect.overlaps(_verticalHinge), isFalse, reason: '$buttonKey');
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'tabletop posture places photo above and action bar + info below crease',
      (tester) async {
        await pumpApp(
          tester,
          ImageViewerPage(
            bytes: _solidPng,
            name: 'tabletop.jpg',
            relPath: 'photos/tabletop.jpg',
            getPhotoMetadata: (_, {serial}) => Completer<Never>().future,
          ),
          size: _duoPortrait,
          builder: withFeatures(const [
            DisplayFeature(
              bounds: _horizontalHinge,
              type: DisplayFeatureType.hinge,
              state: DisplayFeatureState.postureHalfOpened,
            ),
          ]),
        );
        await tester.pump();

        final photoRect = tester.getRect(
          find.byKey(const ValueKey('image_viewer_photo')),
        );
        final actionBarRect = tester.getRect(find.byType(PhotoViewerActionBar));
        expect(photoRect.bottom, lessThanOrEqualTo(_horizontalHinge.top));
        expect(
          actionBarRect.top,
          greaterThanOrEqualTo(_horizontalHinge.bottom),
        );

        await tester.tap(
          find.byKey(const ValueKey('photo_viewer_action_info')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('tabletop.jpg'), findsWidgets);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('VideoViewerPage avoids vertical and tabletop hinges (#6047)', () {
    Future<PlaybackPosition> noPosition(
      String relPath, {
      String? serial,
      Duration? position,
      Duration? duration,
      bool? watched,
    }) async => const PlaybackPosition();

    testWidgets('vertical hinge keeps PlayerControls out of the hinge', (
      tester,
    ) async {
      VideoPlayerPlatform.instance = FakeVideoPlayerPlatform();
      await pumpApp(
        tester,
        VideoViewerPage(
          url: Uri.parse('http://127.0.0.1:8080/media'),
          name: 'clip.mp4',
          readOnly: true,
          canAutoplay: () => false,
          loadPlayback: (_, {serial}) async => const PlaybackPosition(),
          savePlayback: noPosition,
          setPlaybackWatched: (_, {serial, required watched}) async =>
              const PlaybackPosition(),
          loadChapters: (_, {serial}) async => const [],
        ),
        size: _duoLandscape,
        builder: withFeatures(const [
          DisplayFeature(
            bounds: _verticalHinge,
            type: DisplayFeatureType.hinge,
            state: DisplayFeatureState.postureHalfOpened,
          ),
        ]),
      );
      await tester.pump();

      final playButton = tester.getRect(find.byTooltip('Play (Space)'));
      final fullscreenButton = tester.getRect(find.byTooltip('Full screen'));
      expect(playButton.overlaps(_verticalHinge), isFalse);
      expect(fullscreenButton.overlaps(_verticalHinge), isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'tabletop posture places video frame above and PlayerControls below fold',
      (tester) async {
        VideoPlayerPlatform.instance = FakeVideoPlayerPlatform();
        await pumpApp(
          tester,
          VideoViewerPage(
            url: Uri.parse('http://127.0.0.1:8080/media'),
            name: 'clip.mp4',
            readOnly: true,
            canAutoplay: () => false,
            loadPlayback: (_, {serial}) async => const PlaybackPosition(),
            savePlayback: noPosition,
            setPlaybackWatched: (_, {serial, required watched}) async =>
                const PlaybackPosition(),
            loadChapters: (_, {serial}) async => const [],
          ),
          size: _duoPortrait,
          builder: withFeatures(const [
            DisplayFeature(
              bounds: _horizontalHinge,
              type: DisplayFeatureType.hinge,
              state: DisplayFeatureState.postureHalfOpened,
            ),
          ]),
        );
        await tester.pump();

        final frameRect = tester.getRect(find.byType(VideoEditedFrame));
        final controlsRect = tester.getRect(find.byType(PlayerControls));
        expect(frameRect.bottom, lessThanOrEqualTo(_horizontalHinge.top));
        expect(controlsRect.top, greaterThanOrEqualTo(_horizontalHinge.bottom));
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('BookReaderPage avoids vertical and tabletop hinges (#6047)', () {
    Future<BookReaderController> pumpBook(
      WidgetTester tester, {
      required Size size,
      required List<DisplayFeature> features,
    }) async {
      setViewport(tester, size);
      const path = 'books/duo.epub';
      final reachable = StreamController<void>.broadcast();
      addTearDown(reachable.close);
      final controller = BookReaderController(
        path: path,
        onReachable: reachable.stream,
        loadDeviceName: () async => 'iPhone Duo',
        loadDeviceId: () async => 'device-duo',
        loadLocalPlace: (_, {serial}) async => null,
        saveLocalPlace: (_, _, {serial}) async {},
        deleteLocalPlace: (_, {serial}) async {},
        loadManifest: (_, {serial}) async => const BookManifest(
          title: 'Treasure Island',
          chapterSizes: [400, 400],
        ),
        loadChapter: (_, index, {serial}) async => _bookChapter(index),
        searchBook: (_, _, {serial, cursor}) async =>
            const BookSearchPage(hits: []),
        loadReadingState: (_, {serial}) async => const ReadingState(),
        saveReadingState:
            (
              _, {
              serial,
              required locator,
              required progress,
              deviceName,
            }) async => ReadingState(locator: locator, progress: progress),
        loadReaderSettings: () => null,
        saveReaderSettings: (_) async {},
        loadReaderTipsSeen: () => true,
        saveReaderTipsSeen: (_) async {},
        listBooks: (_, _) async => const [],
        loadFont: (_, {regularOnly = false}) async {},
        listAnnotations: (_, {serial}) async => const [],
        saveAnnotation: (a) async => a,
        deleteAnnotation: (_) async {},
        listFiles: (_) async => const <FileNode>[],
        uploadBytes:
            (_, name, _, {serial, overwrite = false, keepBoth = false}) async =>
                [name],
        generateId: () => '00000000-0000-4000-8000-000000000001',
        annotationRetryDelay: Duration.zero,
        setFinished: (_, {required finished}) async {},
        setOrientations: (_) async {},
        keepScreenOn: (_) {},
      );
      addTearDown(controller.dispose);

      final router = GoRouter(
        initialLocation: AppRoutes.bookReaderPath(path, from: AppRoutes.books),
        routes: [
          GoRoute(
            path: AppRoutes.books,
            builder: (_, _) => const Scaffold(body: Text('books')),
          ),
          GoRoute(
            path: '${AppRoutes.bookReader}/:path(.*)',
            builder: (_, state) => BookReaderPage(
              filePath: state.pathParameters['path'] ?? '',
              controller: controller,
              openExternal: (_) {},
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        MaterialApp.router(
          theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
          builder: withFeatures(features),
          routerConfig: router,
        ),
      );
      await tester.pumpAndSettle();
      return controller;
    }

    testWidgets('vertical hinge aligns book spread and scrubber out of hinge', (
      tester,
    ) async {
      await pumpBook(
        tester,
        size: _duoLandscape,
        features: const [
          DisplayFeature(
            bounds: _verticalHinge,
            type: DisplayFeatureType.hinge,
            state: DisplayFeatureState.postureHalfOpened,
          ),
        ],
      );

      final leftPage = tester.getRect(
        find.byKey(const ValueKey('book_page_0')),
      );
      final rightPage = tester.getRect(
        find.byKey(const ValueKey('book_page_1')),
      );
      final scrubber = tester.getRect(find.byType(QuarkBookScrubber));
      expect(leftPage.right, lessThanOrEqualTo(_verticalHinge.left));
      expect(rightPage.left, greaterThanOrEqualTo(_verticalHinge.right));
      expect(scrubber.overlaps(_verticalHinge), isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'tabletop posture keeps book page above and scrubber below fold',
      (tester) async {
        await pumpBook(
          tester,
          size: _duoPortrait,
          features: const [
            DisplayFeature(
              bounds: _horizontalHinge,
              type: DisplayFeatureType.hinge,
              state: DisplayFeatureState.postureHalfOpened,
            ),
          ],
        );

        final pageRect = tester.getRect(
          find.byKey(const ValueKey('book_page_0')),
        );
        final scrubberRect = tester.getRect(find.byType(QuarkBookScrubber));
        final footerRect = tester.getRect(find.byType(QuarkBookFooter));
        expect(pageRect.bottom, lessThanOrEqualTo(_horizontalHinge.top));
        expect(scrubberRect.top, greaterThanOrEqualTo(_horizontalHinge.bottom));
        expect(footerRect.top, greaterThanOrEqualTo(_horizontalHinge.bottom));
        expect(tester.takeException(), isNull);
      },
    );
  });
}
