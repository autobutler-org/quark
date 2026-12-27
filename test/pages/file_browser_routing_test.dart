import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/controllers/photos_controller.dart';
import 'package:quark/models/paginated_photos_response.dart' as wire;
import 'package:quark/models/photo_filter.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/pages/audio_player_page.dart';
import 'package:quark/pages/file_browser_page.dart';
import 'package:quark/pages/file_viewer_page.dart';
import 'package:quark/pages/generic_file_viewer_page.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/pages/pdf_viewer_page.dart';
import 'package:quark/pages/video_viewer_page.dart';
import 'package:quark/router.dart' as app;
import 'package:quark/router.dart' show AppRoutes;
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/cache_manager_image.dart';
import 'package:quark/utils/decode_once_image.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_browser_list_tile.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import '../support/app_settings.dart';
import '../support/fake_io_http.dart';
import '../support/fake_quark_http.dart';
import '../support/fake_video_player_platform.dart';
import '../support/pump.dart';
import '../support/secure_storage.dart';

FakeIoQuark _recordingQuark() => FakeIoQuark((method, url) async {
  if (url.path.endsWith('$apiBasePath/files')) {
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
  return (status: _statusFor(url), body: _bodyFor(url));
});

bool _statNamesAFile(String path) => const [
  '.pdf',
  '.qdoc',
  '.qsheet',
  '.qslide',
  '.jpg',
  '.dat',
  '.csv',
  '.xlsx',
].any(path.endsWith);

int _statusFor(Uri url) {
  final path =
      url.queryParameters['filePath'] ?? url.queryParameters['rootDir'] ?? '';
  return path.startsWith('missing') || path.startsWith('/missing') ? 404 : 200;
}

String _bodyFor(Uri url) {
  if (url.path.endsWith('$apiBasePath/files/stat')) {
    final path = url.queryParameters['filePath'] ?? '';
    final isFile = _statNamesAFile(path);
    return jsonEncode({
      'isDir': !isFile,
      'fileType': isFile ? path.split('.').last : 'folder',
      'name': path.split('/').last,
    });
  }
  if (url.path.endsWith('$apiBasePath/files')) {
    final rootDir = url.queryParameters['rootDir'] ?? '';
    if (rootDir == 'work') {
      return jsonEncode([
        {
          'name': 'notes.qdoc',
          'size': 12,
          'isDir': false,
          'dirPath': '$rootDir/notes.qdoc',
          'fileType': 'qdoc',
        },
        {
          'name': 'budget.qsheet',
          'size': 12,
          'isDir': false,
          'dirPath': '$rootDir/budget.qsheet',
          'fileType': 'qsheet',
        },
        {
          'name': 'deck.qslide',
          'size': 12,
          'isDir': false,
          'dirPath': '$rootDir/deck.qslide',
          'fileType': 'qslide',
        },
        {
          'name': 'table.csv',
          'size': 12,
          'isDir': false,
          'dirPath': '$rootDir/table.csv',
          'fileType': 'csv',
        },
        {
          'name': 'book.xlsx',
          'size': 12,
          'isDir': false,
          'dirPath': '$rootDir/book.xlsx',
          'fileType': 'xlsx',
        },
      ]);
    }
    return jsonEncode([
      {
        'name': 'notes.txt',
        'size': 12,
        'isDir': false,
        'dirPath': '$rootDir/notes.txt',
        'fileType': 'txt',
      },
      {
        'name': 'beach.jpg',
        'size': 12,
        'isDir': false,
        'dirPath': '$rootDir/beach.jpg',
        'fileType': 'image',
      },
      {
        'name': 'song.mp3',
        'size': 12,
        'isDir': false,
        'dirPath': '$rootDir/song.mp3',
        'fileType': 'audio',
      },
      {
        'name': 'report.pdf',
        'size': 12,
        'isDir': false,
        'dirPath': '$rootDir/report.pdf',
        'fileType': 'pdf',
      },
      {
        'name': 'notes.dat',
        'size': 12,
        'isDir': false,
        'dirPath': '$rootDir/notes.dat',
        'fileType': 'other',
      },
      {
        'name': 'clip.mp4',
        'size': 12,
        'isDir': false,
        'dirPath': '$rootDir/clip.mp4',
        'fileType': 'video',
      },
      {
        'name': 'deck.qslide',
        'size': 12,
        'isDir': false,
        'dirPath': '$rootDir/deck.qslide',
        'fileType': 'qslide',
      },
    ]);
  }
  return '[]';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Do NOT install useFakeQuark() at top level: file route uses FakeIoQuark +
  // HttpOverrides.runZoned, while the other two groups use useFakeQuark().
  group('file route', () {
    late FakeIoQuark overrides;

    setUp(() async {
      mockSecureStorage();
      await useTestAppSettings(
        hosts: [HostEntry(name: 'Test', hostAddress: 'http://localhost:8080')],
        mockStorage: false,
      );
      overrides = _recordingQuark();
    });

    tearDown(() {
      resetSharedHttpClient();
      AppSettings.instance.clearApps();
    });

    List<Uri> listingsOf(List<Uri> all, String path) => all
        .where(
          (u) =>
              u.path.endsWith('$apiBasePath/files') &&
              u.queryParameters['rootDir'] == path,
        )
        .toList();

    Future<GoRouter> pumpBrowserRoute(WidgetTester tester, String location) =>
        pumpRouted(
          tester,
          initialLocation: location,
          brightness: Brightness.light,
          settle: false,
          routes: [
            app.router.configuration.routes.whereType<GoRoute>().firstWhere(
              (route) => route.path == '${AppRoutes.viewFile}/:path(.*)',
            ),
            GoRoute(
              path: '${AppRoutes.docs}/:path(.*)',
              builder: (_, _) => const Text('doc editor'),
            ),
            GoRoute(
              path: '${AppRoutes.sheets}/:path(.*)',
              builder: (_, _) => const Text('sheet editor'),
            ),
            GoRoute(
              path: '${AppRoutes.slides}/:path(.*)',
              builder: (_, _) => const Text('slide editor'),
            ),
            GoRoute(
              path: '${AppRoutes.workbookViewer}/:path(.*)',
              builder: (_, _) => const Text('workbook viewer'),
            ),
            GoRoute(
              path: '/files',
              builder: (_, _) => const FileBrowserPage(),
              routes: [
                GoRoute(
                  path: ':path(.*)',
                  builder: (_, state) => FileBrowserPage(
                    initialPath: state.pathParameters['path'],
                    deviceSerial: state.uri.queryParameters['serial'] ?? '',
                  ),
                ),
              ],
            ),
          ],
        );

    testWidgets('a route pointing at a file opens it at its own URL', (
      tester,
    ) async {
      await HttpOverrides.runZoned(() async {
        final router = await pumpBrowserRoute(tester, '/files/report.pdf');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(router.state.uri.path, '/view/report.pdf');
        expect(find.byType(PdfViewerPage), findsOneWidget);
        expect(find.byType(FileBrowserPage), findsNothing);

        await tester.pump(const Duration(seconds: 60));
        await tester.pump(const Duration(seconds: 60));

        expect(
          listingsOf(overrides.requested, 'report.pdf'),
          isEmpty,
          reason:
              'GET $apiBasePath/files?rootDir=report.pdf can only 404 — the path '
              'names a file, not a directory',
        );
      }, createHttpClient: overrides.createHttpClient);
    });

    testWidgets('a presentation opens saying which folder it came from', (
      tester,
    ) async {
      await HttpOverrides.runZoned(() async {
        final router = await pumpBrowserRoute(
          tester,
          '/files/talks/deck.qslide',
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(find.text('slide editor'), findsOneWidget);
        expect(
          router.state.uri.toString(),
          '/slides/talks/deck.qslide?from=/files/talks',
        );
      }, createHttpClient: overrides.createHttpClient);
    });

    testWidgets('a drive link to a file does not reopen it on back', (
      tester,
    ) async {
      const link = '/files/papers/report.pdf?serial=STICK';
      final history = <String>[link];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.navigation, (call) async {
            if (call.method != 'routeInformationUpdated') return null;
            final args = call.arguments as Map;
            final uri = (args['uri'] ?? args['location']).toString();
            if (args['replace'] == true && history.isNotEmpty) {
              history.last = uri;
            } else {
              history.add(uri);
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.navigation, null),
      );

      await HttpOverrides.runZoned(() async {
        final router = await pumpBrowserRoute(tester, link);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(find.byType(PdfViewerPage), findsOneWidget);
        expect(
          router.state.uri.toString(),
          '/view/papers/report.pdf?serial=STICK',
        );

        await tester.tap(find.byType(BackButton));
        // The folder is laid under the viewer, which then slides off it.
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(router.state.uri.toString(), '/files/papers?serial=STICK');
        expect(find.byType(PdfViewerPage), findsNothing);
        expect(history, ['/files/papers?serial=STICK']);
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 1));
      }, createHttpClient: overrides.createHttpClient);
    });

    testWidgets('a folder route that does not exist ends in an error', (
      tester,
    ) async {
      final overrides = _recordingQuark();
      await HttpOverrides.runZoned(() async {
        await pumpApp(
          tester,
          const FileBrowserPage(initialPath: 'missing'),
          brightness: Brightness.light,
        );
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }

        expect(listingsOf(overrides.requested, 'missing'), isNotEmpty);
        expect(find.text('Opening folder'), findsNothing);
        expect(find.text('Go to /files'), findsOneWidget);
      }, createHttpClient: overrides.createHttpClient);
    });

    testWidgets('a route resolving to a file never flashes the empty state', (
      tester,
    ) async {
      await HttpOverrides.runZoned(() async {
        await pumpBrowserRoute(tester, '/files/report.pdf');
        for (var i = 0; i < 8; i++) {
          expect(
            find.text('No files yet'),
            findsNothing,
            reason: 'the deep link names a file, not an empty folder',
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        await tester.pump(const Duration(milliseconds: 300));
      }, createHttpClient: overrides.createHttpClient);
    });

    testWidgets(
      'a folder route never flashes the empty state before its list',
      (tester) async {
        await HttpOverrides.runZoned(() async {
          await pumpApp(
            tester,
            const FileBrowserPage(initialPath: '/Documents'),
            brightness: Brightness.light,
          );
          for (var i = 0; i < 40; i++) {
            expect(
              find.text('No files yet'),
              findsNothing,
              reason:
                  '/Documents has files — the listing was just still in flight',
            );
            await tester.pump(const Duration(milliseconds: 20));
          }
          expect(find.text('notes.txt'), findsOneWidget);
        }, createHttpClient: overrides.createHttpClient);
      },
    );

    testWidgets('a folder route is still listed', (tester) async {
      await HttpOverrides.runZoned(() async {
        await pumpApp(
          tester,
          const FileBrowserPage(initialPath: '/Documents'),
          brightness: Brightness.light,
        );
        await tester.pump(const Duration(seconds: 1));

        expect(listingsOf(overrides.requested, 'Documents'), isNotEmpty);
      }, createHttpClient: overrides.createHttpClient);
    });

    Future<GoRouter> clickFile(
      WidgetTester tester,
      String location,
      String name,
    ) async {
      final router = await pumpBrowserRoute(tester, location);
      await tester.pump(const Duration(seconds: 1));

      await tester.tap(find.text(name));
      await tester.pump();
      return router;
    }

    Future<GoRouter> clickPhoto(WidgetTester tester, String location) async {
      final router = await clickFile(tester, location, 'beach.jpg');
      await tester.pump();
      expect(find.byType(ImageViewerPage, skipOffstage: false), findsOneWidget);

      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(
        overrides.requested.where(
          (u) =>
              u.path.endsWith('/files/stat') &&
              (u.queryParameters['filePath'] ?? '').endsWith('beach.jpg'),
        ),
        isEmpty,
        reason: 'the listing already said this is an image',
      );
      expect(find.byType(ImageViewerPage), findsOneWidget);
      return router;
    }

    testWidgets('clicking a photo opens it at its own URL', (tester) async {
      await HttpOverrides.runZoned(() async {
        final router = await clickPhoto(tester, '/files/photos');
        expect(router.state.uri.path, '/view/photos/beach.jpg');
        expect(find.byType(FileBrowserPage), findsNothing);
      }, createHttpClient: overrides.createHttpClient);
    });

    testWidgets('clicking a photo in the home folder shows its URL', (
      tester,
    ) async {
      await HttpOverrides.runZoned(() async {
        final router = await clickPhoto(tester, '/files');
        expect(router.state.uri.path, '/view/beach.jpg');
        expect(find.byType(FileBrowserPage), findsNothing);
      }, createHttpClient: overrides.createHttpClient);
    });

    // #5724: Files used to be rebuilt, so a file opened from a search closed
    // to its folder with the search gone.
    testWidgets('closing a photo found by a search returns to the results', (
      tester,
    ) async {
      final quark = FakeIoQuark((method, url) async {
        if (url.path.endsWith('/files/search')) {
          return (
            status: 200,
            body: jsonEncode([
              {
                'name': 'sunset.jpg',
                'size': 12,
                'isDir': false,
                'dirPath': 'elsewhere/sunset.jpg',
                'fileType': 'image',
              },
            ]),
          );
        }
        return (status: _statusFor(url), body: _bodyFor(url));
      });
      await HttpOverrides.runZoned(() async {
        final router = await pumpBrowserRoute(tester, '/files/photos');
        await tester.pump(const Duration(seconds: 1));
        final files = tester.state(find.byType(FileBrowserPage));
        await tester.tap(find.byKey(const ValueKey('file_top_bar_search')));
        await tester.pump();
        await tester.enterText(find.byType(EditableText).last, 'sun');
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));

        await tester.tap(find.text('sunset.jpg'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(router.state.uri.path, '/view/elsewhere/sunset.jpg');

        await tester.tap(find.byKey(const ValueKey('image_viewer_close')));
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));
        expect(router.state.uri.path, '/files/photos');
        expect(tester.state(find.byType(FileBrowserPage)), same(files));
        expect(find.text('sunset.jpg'), findsOneWidget);
        expect(find.text('beach.jpg'), findsNothing);

        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 1));
      }, createHttpClient: quark.createHttpClient);
    });

    testWidgets('clicking a pdf opens it at its own URL', (tester) async {
      await HttpOverrides.runZoned(() async {
        final router = await clickFile(tester, '/files/papers', 'report.pdf');
        await tester.pump(const Duration(seconds: 1));

        expect(router.state.uri.path, '/view/papers/report.pdf');
        expect(find.byType(PdfViewerPage), findsOneWidget);
      }, createHttpClient: overrides.createHttpClient);
    });

    group('clicking a video', () {
      late VideoPlayerPlatform realPlatform;

      setUp(() {
        realPlatform = VideoPlayerPlatform.instance;
        VideoPlayerPlatform.instance = FakeVideoPlayerPlatform();
      });

      tearDown(() => VideoPlayerPlatform.instance = realPlatform);

      Future<GoRouter> clickVideo(WidgetTester tester, String folder) async {
        final router = await clickFile(tester, folder, 'clip.mp4');
        await tester.pump(const Duration(seconds: 1));
        await tester.pump();
        return router;
      }

      Future<void> unmount(WidgetTester tester) async {
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpWidget(const SizedBox());
      }

      for (final folder in ['/files', '/files/movies']) {
        final clip = folder == '/files'
            ? '/view/clip.mp4'
            : '/view/${folder.substring(7)}/clip.mp4';

        testWidgets('in $folder shows the video at $clip', (tester) async {
          await HttpOverrides.runZoned(() async {
            final router = await clickVideo(tester, folder);
            expect(router.state.uri.path, clip);
            expect(find.byType(VideoViewerPage), findsOneWidget);
            await unmount(tester);
          }, createHttpClient: overrides.createHttpClient);
        });

        testWidgets('in $folder, browser back closes it', (tester) async {
          await HttpOverrides.runZoned(() async {
            final router = await clickVideo(tester, folder);
            await router.routeInformationProvider.didPushRouteInformation(
              RouteInformation(uri: Uri.parse(folder)),
            );
            await tester.pump();
            await tester.pump(const Duration(seconds: 1));

            expect(router.state.uri.path, folder);
            expect(find.byType(VideoViewerPage), findsNothing);
            expect(find.byType(FileBrowserPage), findsOneWidget);
            await unmount(tester);
          }, createHttpClient: overrides.createHttpClient);
        });

        testWidgets('in $folder, closing it returns to the folder', (
          tester,
        ) async {
          await HttpOverrides.runZoned(() async {
            final router = await clickVideo(tester, folder);
            await tester.tap(find.byType(BackButton));
            await tester.pump();
            await tester.pump(const Duration(seconds: 1));

            expect(router.state.uri.path, folder);
            expect(find.byType(VideoViewerPage), findsNothing);
            expect(find.byType(FileBrowserPage), findsOneWidget);
            await unmount(tester);
          }, createHttpClient: overrides.createHttpClient);
        });
      }
    });

    group('images and the generic viewer', () {
      final cases = <(String folder, String name, Type viewer)>[
        ('/files', 'beach.jpg', ImageViewerPage),
        ('/files/photos', 'beach.jpg', ImageViewerPage),
        ('/files', 'notes.dat', GenericFileViewerPage),
        ('/files/papers', 'notes.dat', GenericFileViewerPage),
      ];

      String viewPath(String folder, String name) => folder == '/files'
          ? '/view/$name'
          : '/view/${folder.substring('/files/'.length)}/$name';

      Future<void> unmount(WidgetTester tester) async {
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpWidget(const SizedBox());
      }

      void watchHistory(List<String> history) {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.navigation, (call) async {
              if (call.method != 'routeInformationUpdated') return null;
              final args = call.arguments as Map;
              final uri = (args['uri'] ?? args['location']).toString();
              if (args['replace'] == true && history.isNotEmpty) {
                history.last = uri;
              } else {
                history.add(uri);
              }
              return null;
            });
        addTearDown(
          () => TestDefaultBinaryMessengerBinding
              .instance
              .defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.navigation, null),
        );
      }

      for (final (folder, name, viewer) in cases) {
        final opened = viewPath(folder, name);

        testWidgets('tapping $name from $folder opens $opened', (tester) async {
          final history = <String>[folder];
          watchHistory(history);

          await HttpOverrides.runZoned(() async {
            final router = await clickFile(tester, folder, name);
            await tester.pump(const Duration(seconds: 1));

            expect(router.state.uri.path, opened);
            expect(find.byType(viewer), findsOneWidget);
            expect(find.byType(FileBrowserPage), findsNothing);
            expect(history, [folder, opened]);
            await unmount(tester);
          }, createHttpClient: overrides.createHttpClient);
        });

        testWidgets('browser back from $name in $folder returns there', (
          tester,
        ) async {
          await HttpOverrides.runZoned(() async {
            final router = await clickFile(tester, folder, name);
            await tester.pump(const Duration(seconds: 1));
            await router.routeInformationProvider.didPushRouteInformation(
              RouteInformation(uri: Uri.parse(folder)),
            );
            await tester.pump();
            await tester.pump(const Duration(seconds: 1));

            expect(router.state.uri.path, folder);
            expect(find.byType(viewer), findsNothing);
            expect(find.byType(FileBrowserPage), findsOneWidget);
            await unmount(tester);
          }, createHttpClient: overrides.createHttpClient);
        });

        testWidgets('closing $name in $folder returns there', (tester) async {
          final history = <String>[folder];
          watchHistory(history);

          await HttpOverrides.runZoned(() async {
            final router = await clickFile(tester, folder, name);
            await tester.pump(const Duration(seconds: 1));
            expect(history, [folder, opened]);
            final close = viewer == ImageViewerPage
                ? find.byKey(const ValueKey('image_viewer_close'))
                : find.byType(BackButton);
            await tester.tap(close);
            await tester.pump();
            await tester.pump(const Duration(seconds: 1));

            expect(router.state.uri.path, folder);
            expect(find.byType(viewer), findsNothing);
            expect(find.byType(FileBrowserPage), findsOneWidget);
            expect(history, [folder, folder]);
            await unmount(tester);
          }, createHttpClient: overrides.createHttpClient);
        });
      }

      final links = <(String link, String opened, Type viewer)>[
        ('/files/beach.jpg', '/view/beach.jpg', ImageViewerPage),
        ('/files/photos/beach.jpg', '/view/photos/beach.jpg', ImageViewerPage),
        ('/files/notes.dat', '/view/notes.dat', GenericFileViewerPage),
        (
          '/files/papers/notes.dat',
          '/view/papers/notes.dat',
          GenericFileViewerPage,
        ),
        ('/view/photos/beach.jpg', '/view/photos/beach.jpg', ImageViewerPage),
        (
          '/view/papers/notes.dat',
          '/view/papers/notes.dat',
          GenericFileViewerPage,
        ),
      ];

      for (final (link, opened, viewer) in links) {
        testWidgets('opening $link shows $opened', (tester) async {
          await HttpOverrides.runZoned(() async {
            final router = await pumpBrowserRoute(tester, link);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 500));

            expect(router.state.uri.path, opened);
            expect(find.byType(viewer), findsOneWidget);
            expect(find.byType(FileBrowserPage), findsNothing);
            await unmount(tester);
          }, createHttpClient: overrides.createHttpClient);
        });
      }
    });

    group('cross-app editor grant gating (#4119)', () {
      for (final (name, granted, editorText) in [
        ('notes.qdoc', AppId.docs, 'doc editor'),
        ('budget.qsheet', AppId.sheets, 'sheet editor'),
        ('deck.qslide', AppId.slides, 'slide editor'),
      ]) {
        testWidgets('opens $name in generic viewer when $granted is revoked', (
          tester,
        ) async {
          AppSettings.instance.setApps([AppId.files]);
          await HttpOverrides.runZoned(() async {
            final router = await clickFile(tester, '/files/work', name);
            await tester.pump(const Duration(milliseconds: 500));

            expect(router.state.uri.path, '/view/work/$name');
            expect(find.byType(GenericFileViewerPage), findsOneWidget);
            expect(find.text('Download'), findsOneWidget);
            expect(find.text(editorText), findsNothing);
            await tester.pump(const Duration(seconds: 1));
            await tester.pumpWidget(const SizedBox());
          }, createHttpClient: overrides.createHttpClient);
        });

        testWidgets('opens $name in editor when $granted is granted', (
          tester,
        ) async {
          AppSettings.instance.setApps([AppId.files, granted]);
          await HttpOverrides.runZoned(() async {
            await clickFile(tester, '/files/work', name);
            await tester.pump(const Duration(milliseconds: 500));

            expect(find.text(editorText), findsOneWidget);
            expect(find.byType(GenericFileViewerPage), findsNothing);
            await tester.pump(const Duration(seconds: 1));
            await tester.pumpWidget(const SizedBox());
          }, createHttpClient: overrides.createHttpClient);
        });
      }

      testWidgets('opens table.csv in generic viewer without sheets grant', (
        tester,
      ) async {
        AppSettings.instance.setApps([AppId.files]);
        await HttpOverrides.runZoned(() async {
          final router = await clickFile(tester, '/files/work', 'table.csv');
          await tester.pump(const Duration(milliseconds: 500));

          expect(router.state.uri.path, '/view/work/table.csv');
          expect(find.byType(GenericFileViewerPage), findsOneWidget);
          expect(find.text('Convert to .qsheet?'), findsNothing);
          await tester.pump(const Duration(seconds: 1));
          await tester.pumpWidget(const SizedBox());
        }, createHttpClient: overrides.createHttpClient);
      });

      testWidgets('offers conversion for table.csv when sheets is granted', (
        tester,
      ) async {
        AppSettings.instance.setApps([AppId.files, AppId.sheets]);
        await HttpOverrides.runZoned(() async {
          await clickFile(tester, '/files/work', 'table.csv');
          await tester.pumpAndSettle();

          expect(find.text('Convert to .qsheet?'), findsOneWidget);
          await tester.tap(find.text('Cancel'));
          await tester.pumpAndSettle();
          await tester.pump(const Duration(seconds: 1));
          await tester.pumpWidget(const SizedBox());
        }, createHttpClient: overrides.createHttpClient);
      });

      for (final apps in [
        [AppId.files],
        [AppId.files, AppId.sheets],
      ]) {
        testWidgets(
          'opens book.xlsx in the read-only workbook viewer with apps $apps',
          (tester) async {
            AppSettings.instance.setApps(apps);
            await HttpOverrides.runZoned(() async {
              final router = await clickFile(
                tester,
                '/files/work',
                'book.xlsx',
              );
              await tester.pump(const Duration(milliseconds: 500));

              expect(router.state.uri.path, '/workbook/work/book.xlsx');
              expect(find.text('workbook viewer'), findsOneWidget);
              expect(find.text('Convert to .qsheet?'), findsNothing);
              await tester.pump(const Duration(seconds: 1));
              await tester.pumpWidget(const SizedBox());
            }, createHttpClient: overrides.createHttpClient);
          },
        );
      }
    });
  });

  // #3337: tapping a file in Files opened its viewer on the first *selected*
  // device rather than the device the file is on.
  group('open viewer serial', () {
    useFakeQuark();

    Map<String, Object?> device(String name, {String serial = ''}) => {
      'name': name,
      'devicePath': '/dev/$name',
      'mountPoint': '/mnt/$name',
      'isInternal': serial.isEmpty,
      'isEnabled': true,
      if (serial.isNotEmpty) 'usbInfo': {'serial': serial},
    };

    Map<String, Object?> onB(String name, String fileType) => {
      'name': name,
      'size': 12,
      'isDir': false,
      'deviceName': 'B',
      'devicePath': '/dev/B',
      'deviceSerial': 'B',
      'dirPath': 'trip/$name',
      'fileType': fileType,
    };

    late VideoPlayerPlatform realVideoPlatform;

    setUp(() async {
      realVideoPlatform = VideoPlayerPlatform.instance;
      VideoPlayerPlatform.instance = FakeVideoPlayerPlatform();
      answerWith((request) {
        final path = request.url.path;
        if (path.endsWith('/storage/devices/status')) {
          return http.Response(
            jsonEncode({
              'devices': [device('A'), device('B', serial: 'B')],
            }),
            200,
          );
        }
        if (path.endsWith('$apiBasePath/files/stat') &&
            request.url.queryParameters['filePath'] != '/trip') {
          return http.Response(
            jsonEncode({'isDir': false, 'fileType': 'generic', 'name': ''}),
            200,
          );
        }
        if (path.endsWith('$apiBasePath/files')) {
          return http.Response(
            jsonEncode([
              onB('photo.jpg', 'image'),
              onB('logo.svg', 'svg'),
              onB('clip.mp4', 'video'),
              onB('song.mp3', 'audio'),
              onB('report.pdf', 'pdf'),
              onB('bundle.zip', 'archive'),
            ]),
            200,
          );
        }
        return http.Response(path.endsWith('/health') ? '{}' : '[]', 200);
      });
      await useTestAppSettings(
        hosts: [HostEntry(name: 'Test', hostAddress: 'http://localhost:8080')],
      );
      StorageService.invalidateDeviceCache();
    });

    tearDown(() {
      VideoPlayerPlatform.instance = realVideoPlatform;
      StorageService.invalidateDeviceCache();
    });

    Future<GoRouter> pumpBrowserRoute(WidgetTester tester) async {
      final router = await pumpRouted(
        tester,
        size: const Size(1600, 1000),
        brightness: Brightness.light,
        settle: false,
        initialLocation: '/files/trip',
        routes: [
          app.router.configuration.routes.whereType<GoRoute>().firstWhere(
            (route) => route.path == '${AppRoutes.viewFile}/:path(.*)',
          ),
          GoRoute(
            path: '/files',
            builder: (_, _) => const FileBrowserPage(),
            routes: [
              GoRoute(
                path: ':path(.*)',
                builder: (_, state) =>
                    FileBrowserPage(initialPath: state.pathParameters['path']),
              ),
            ],
          ),
        ],
      );
      await tester.pump(const Duration(seconds: 1));
      return router;
    }

    Future<void> toggleDevice(WidgetTester tester, String name) async {
      await tester.tap(find.byKey(ValueKey('file_top_bar_device_/dev/$name')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    bool askedForOnB(String name) => requests.any(
      (r) =>
          r.url.queryParameters['serial'] == 'B' &&
          r.url.queryParameters.values.any((v) => v.endsWith(name)),
    );

    final kinds = <String, String? Function(WidgetTester)>{
      'photo.jpg': (t) =>
          t.widget<ImageViewerPage>(find.byType(ImageViewerPage)).serial,
      'logo.svg': (_) => askedForOnB('logo.svg') ? 'B' : null,
      'clip.mp4': (t) => t
          .widget<VideoViewerPage>(find.byType(VideoViewerPage))
          .url
          .queryParameters['serial'],
      'song.mp3': (t) => t
          .widget<AudioPlayerPage>(find.byType(AudioPlayerPage))
          .url
          .queryParameters['serial'],
      'report.pdf': (t) =>
          t.widget<PdfViewerPage>(find.byType(PdfViewerPage)).serial,
    };

    const selections = <String, List<String>>{
      'every device selected': [],
      'only A selected': ['B'],
      'only B selected': ['A'],
    };

    for (final MapEntry(key: selection, value: deselect)
        in selections.entries) {
      group('with $selection', () {
        for (final MapEntry(key: name, value: viewerSerial) in kinds.entries) {
          testWidgets('$name opens on its own device', (tester) async {
            final router = await pumpBrowserRoute(tester);
            for (final device in deselect) {
              await toggleDevice(tester, device);
            }

            await tester.tap(find.text(name));
            await tester.pump();
            await tester.pump(const Duration(seconds: 1));
            await tester.pump();

            expect(router.state.uri.path, '/view/trip/$name');
            expect(router.state.uri.queryParameters['serial'], 'B');
            expect(
              tester.widget<FileViewerPage>(find.byType(FileViewerPage)).serial,
              'B',
            );
            expect(viewerSerial(tester), 'B');
            if (name == 'photo.jpg') {
              expect(askedForOnB(name), isTrue, reason: 'the photo is on B');
            }

            await tester.pump(const Duration(seconds: 1));
            await MusicPlayerController.instance.stop();
            await tester.pumpWidget(const SizedBox());
            await tester.pump();
          });
        }
      });
    }

    testWidgets('an archive is listed from its own device', (tester) async {
      await pumpBrowserRoute(tester);

      await tester.tap(find.text('bundle.zip'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      final listings = requests.where(
        (r) => r.url.path.endsWith('$apiBasePath/files/list-archive'),
      );
      expect(listings, isNotEmpty);
      expect(
        listings.map((r) => r.url.queryParameters['serial']),
        everyElement('B'),
      );
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpWidget(const SizedBox());
    });

    test("Photos opens a photo with that photo's own serial", () async {
      final downloads = <String?>[];
      final controller = PhotosController(
        isWeb: true,
        activeHost: () => 'http://localhost:8080',
        getPhotos:
            ({
              int offset = 0,
              int limit = 50,
              String? serial,
              PhotoSortField sort = PhotoSortField.added,
              PhotoSortOrder order = PhotoSortOrder.desc,
              PhotoFilter filter = PhotoFilter.none,
            }) async => wire.PaginatedPhotosResponse(
              photos: [
                wire.PhotoItem(
                  relPath: 'trip/photo.jpg',
                  fileName: 'photo.jpg',
                  size: 1,
                  mtime: 0,
                  serial: 'B',
                ),
              ],
              total: 1,
              offset: offset,
              limit: limit,
            ),
        listFavoriteKeys: () async => {},
        listAlbums: ({bool tree = false}) async => [],
        downloadFileBytes: (path, {String? serial, String? fileName}) async {
          downloads.add(serial);
          return Uint8List.fromList([1]);
        },
      );
      await controller.refresh();

      final opened = await controller.openPhotoAt(0);

      expect(opened?.$4, 'B');
      expect(downloads, ['B']);
      controller.dispose();
    });
  });

  // #3355: after a photo was opened from Files and the viewer closed, the
  // list's thumbnails sat one row off.
  group('viewer thumbnails', () {
    useFakeQuark();

    final names = [for (var i = 1; i <= 8; i++) 'files-photo-000$i.jpg'];

    Map<String, Object?> device(String name, {String serial = ''}) => {
      'name': name,
      'devicePath': '/dev/$name',
      'mountPoint': '/mnt/$name',
      'isInternal': serial.isEmpty,
      'isEnabled': true,
      if (serial.isNotEmpty) 'usbInfo': {'serial': serial},
    };

    Map<String, Object?> image(String name, String serial) => {
      'name': name,
      'size': 12,
      'isDir': false,
      'deviceName': serial.isEmpty ? 'A' : serial,
      'devicePath': '/dev/${serial.isEmpty ? 'A' : serial}',
      'deviceSerial': serial,
      'dirPath': 'users/me/$name',
      'fileType': 'image',
    };

    Future<void> setUpHost(String serial) async {
      answerWith((request) {
        final path = request.url.path;
        if (path.endsWith('/storage/devices/status')) {
          return http.Response(
            jsonEncode({
              'devices': [device('A'), device('B', serial: 'B')],
            }),
            200,
          );
        }
        if (path.endsWith('$apiBasePath/files')) {
          return http.Response(
            jsonEncode([for (final name in names) image(name, serial)]),
            200,
          );
        }
        return http.Response(path.endsWith('/health') ? '{}' : '[]', 200);
      });
      await useTestAppSettings(
        hosts: [HostEntry(name: 'Test', hostAddress: 'http://localhost:8080')],
      );
      StorageService.invalidateDeviceCache();
    }

    tearDown(StorageService.invalidateDeviceCache);

    Future<GoRouter> pumpBrowserRoute(WidgetTester tester) async {
      final router = await pumpRouted(
        tester,
        size: const Size(1600, 1000),
        brightness: Brightness.light,
        settle: false,
        initialLocation: '/files/users/me',
        routes: [
          app.router.configuration.routes.whereType<GoRoute>().firstWhere(
            (route) => route.path == '${AppRoutes.viewFile}/:path(.*)',
          ),
          GoRoute(
            path: '/files',
            builder: (_, _) => const FileBrowserPage(),
            routes: [
              GoRoute(
                path: ':path(.*)',
                builder: (_, state) =>
                    FileBrowserPage(initialPath: state.pathParameters['path']),
              ),
            ],
          ),
        ],
      );
      await tester.pump(const Duration(seconds: 1));
      return router;
    }

    void expectThumbnailsOnTheirRows(WidgetTester tester) {
      final tiles = find.byType(FileBrowserListTile);
      expect(tiles, findsNWidgets(names.length));
      for (final element in tiles.evaluate()) {
        final item = (element.widget as FileBrowserListTile).item;
        final image = tester.widget<Image>(
          find.descendant(
            of: find.byWidget(element.widget),
            matching: find.byType(Image),
          ),
        );
        expect(image.key, ValueKey('${item.deviceSerial}:${item.apiPath}'));
        expect(image.image, isA<DecodeOnceImage>());
        final cached =
            ((image.image as DecodeOnceImage).image as ResizeImage)
                    .imageProvider
                as CacheManagerImage;
        final url = Uri.parse(cached.url);
        expect(url.path, endsWith('/thumbnails/${item.apiPath}'));
        expect(url.queryParameters['serial'] ?? '', item.deviceSerial);
      }
    }

    for (final serial in ['', 'B']) {
      final where = serial.isEmpty ? 'the built-in drive' : 'device $serial';
      testWidgets('closing the viewer leaves each thumbnail on its row '
          '($where)', (tester) async {
        await setUpHost(serial);
        final router = await pumpBrowserRoute(tester);
        expectThumbnailsOnTheirRows(tester);

        await tester.tap(find.text('files-photo-0004.jpg'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(router.state.uri.path, '/view/users/me/files-photo-0004.jpg');
        expect(find.byType(FileViewerPage), findsOneWidget);

        final viewer = tester.state(find.byType(FileViewerPage));
        Router.neglect(
          viewer.context,
          () => viewer.context.go(
            AppRoutes.containingFolder(
              'users/me/files-photo-0004.jpg',
              serial: serial,
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(router.state.uri.path, '/files/users/me');

        expectThumbnailsOnTheirRows(tester);

        await tester.pump(const Duration(seconds: 1));
        await tester.pumpWidget(const SizedBox());
      });
    }
  });
}
