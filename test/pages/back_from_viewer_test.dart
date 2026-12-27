import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/pages/file_viewer_page.dart';
import 'package:quark/router.dart' as app;
import 'package:quark/router.dart' show AppRoutes;
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_page_navigation.dart';
import 'package:quark/widgets/layout/file_route_chrome.dart';

import '../support/pump.dart';

/// #5724: closing a file slid the next page in from the right, as if going
/// forward, and that page was a new one, so its scroll position was gone.
void main() {
  /// The browser's history, from what the app reports to the engine: the URL
  /// and state of each entry.
  final history = <(String, Object?)>[];

  setUp(() {
    history.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.navigation, (call) async {
          if (call.method != 'routeInformationUpdated') return null;
          final args = call.arguments as Map;
          final entry = (args['uri'].toString(), args['state'] as Object?);
          if (args['replace'] == true && history.isNotEmpty) {
            history.last = entry;
          } else {
            history.add(entry);
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.navigation, null);
  });

  List<String> urls() => [for (final (url, _) in history) url];

  Widget list(String name) => Scaffold(
    body: ListView.builder(
      key: ValueKey(name),
      itemCount: 100,
      itemExtent: 50,
      itemBuilder: (_, i) => Text('$name $i'),
    ),
  );

  /// Folders and Books as long lists, a photo or an unknown file at `/view`
  /// and a source file at `/code`.
  Future<GoRouter> pump(
    WidgetTester tester,
    String location, {
    void Function(GoRouter router)? beforeApp,
  }) async {
    final router = await pumpRouted(
      tester,
      beforeApp: beforeApp,
      initialLocation: location,
      settle: false,
      routes: [
        GoRoute(
          path: '${AppRoutes.viewFile}/:path(.*)',
          builder: (_, state) => FileViewerPage(
            key: ValueKey(state.uri.toString()),
            filePath: state.pathParameters['path']!,
            serial: state.uri.queryParameters['serial'] ?? '',
            downloadBytes: (_, {serial}) async => null,
            downloadPreview: (_, {serial}) async =>
                throw ApiException(404, 'no preview'),
            listFiles: (_, {serials}) async => [],
            statFile: (_, {serial}) async {},
          ),
        ),
        GoRoute(
          path: '${AppRoutes.codeViewer}/:path(.*)',
          builder: (_, state) => FileRouteChrome(
            filePath: state.pathParameters['path']!,
            deviceSerial: state.uri.queryParameters['serial'] ?? '',
            body: const Text('source'),
          ),
        ),
        // Bare Books goes to its first tab, as in the app.
        GoRoute(path: '/books', redirect: (_, _) => '/books/library'),
        GoRoute(path: '/books/library', builder: (_, _) => list('book')),
        GoRoute(path: '/files/:path(.*)', builder: (_, _) => list('row')),
      ],
    );
    await tester.pump(const Duration(seconds: 1));
    return router;
  }

  Future<void> open(WidgetTester tester, GoRouter router, String url) async {
    openFilePage(router, url);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  AnimationStatus transitionOf(WidgetTester tester, Finder finder) =>
      ModalRoute.of(tester.element(finder))!.animation!.status;

  /// Closes the file with [close] and checks, part way, that the file is what
  /// moves: away, off a [page] that is already in place.
  Future<void> expectSlidesBack(
    WidgetTester tester,
    Future<void> Function() close, {
    required Finder file,
    String page = 'row',
  }) async {
    await close();
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(transitionOf(tester, file), AnimationStatus.reverse);
    expect(
      transitionOf(tester, find.byKey(ValueKey(page))),
      AnimationStatus.completed,
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(file, findsNothing);
    expect(find.byKey(ValueKey(page)), findsOneWidget);
  }

  final viewer = find.byType(FileViewerPage);
  final chrome = find.byType(FileRouteChrome);
  final platforms = TargetPlatformVariant(const {
    TargetPlatform.iOS,
    TargetPlatform.android,
    TargetPlatform.macOS,
    TargetPlatform.linux,
  });

  final exits = <String, (String, Finder, Future<void> Function(WidgetTester))>{
    'the X on a photo': (
      '/view/trip/a.jpg',
      viewer,
      (tester) => tester.tap(find.byKey(const ValueKey('image_viewer_close'))),
    ),
    'Escape on a photo': (
      '/view/trip/a.jpg',
      viewer,
      (tester) => tester.sendKeyEvent(LogicalKeyboardKey.escape),
    ),
    'a system back on a photo': (
      '/view/trip/a.jpg',
      viewer,
      (tester) => tester.binding.handlePopRoute(),
    ),
    'the back arrow on an unknown file': (
      '/view/trip/a.dat',
      viewer,
      (tester) => tester.tap(find.byType(BackButton)),
    ),
    'a system back on an unknown file': (
      '/view/trip/a.dat',
      viewer,
      (tester) => tester.binding.handlePopRoute(),
    ),
    'the back arrow on a source file': (
      '/code/trip/a.go',
      chrome,
      (tester) => tester.tap(find.byType(BackButton)),
    ),
    'a system back on a source file': (
      '/code/trip/a.go',
      chrome,
      (tester) => tester.binding.handlePopRoute(),
    ),
  };

  for (final MapEntry(key: name, value: (url, file, close)) in exits.entries) {
    testWidgets('$name uncovers the page it was opened over', (tester) async {
      final router = await pump(tester, '/files/trip?serial=USB');
      await tester.drag(
        find.byKey(const ValueKey('row')),
        const Offset(0, -900),
      );
      await tester.pumpAndSettle();
      final top = find.text('row 25');
      final before = tester.getTopLeft(top);

      await open(tester, router, url);
      await expectSlidesBack(tester, () => close(tester), file: file);

      expect(router.state.uri.toString(), '/files/trip?serial=USB');
      expect(tester.getTopLeft(top), before);
    }, variant: platforms);

    testWidgets('$name with nothing underneath goes back to the folder', (
      tester,
    ) async {
      final router = await pump(tester, '$url?serial=USB');
      await expectSlidesBack(tester, () => close(tester), file: file);

      expect(router.state.uri.toString(), '/files/trip?serial=USB');
      expect(router.canPop(), isFalse);
      expect(urls(), ['/files/trip?serial=USB']);
    }, variant: platforms);
  }

  testWidgets('a file opened by go goes back to its ?from=', (tester) async {
    final router = await pump(tester, '/view/trip/a.jpg?from=/books');
    await expectSlidesBack(
      tester,
      () => tester.tap(find.byKey(const ValueKey('image_viewer_close'))),
      file: viewer,
      page: 'book',
    );
    expect(router.state.uri.toString(), '/books/library');
  });

  testWidgets('a file opened over another file closes back to it', (
    tester,
  ) async {
    final router = await pump(tester, '/files/trip');
    await open(tester, router, '/view/trip/a.jpg');
    await open(tester, router, '/view/trip/b.dat');

    leaveFilePage(tester.element(viewer), 'trip/b.dat');
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(router.state.uri.toString(), '/view/trip/a.jpg');
    expect(urls(), ['/files/trip', '/view/trip/a.jpg', '/view/trip/a.jpg']);
  });

  group('in a browser', () {
    testWidgets('the file has its own entry, and closing replaces it', (
      tester,
    ) async {
      final router = await pump(tester, '/files/trip');
      await open(tester, router, '/view/trip/a.jpg');
      expect(urls(), ['/files/trip', '/view/trip/a.jpg']);

      await tester.tap(find.byKey(const ValueKey('image_viewer_close')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(urls(), ['/files/trip', '/files/trip']);
    });

    testWidgets('Back slides back to the same page, and Forward reopens it', (
      tester,
    ) async {
      final router = await pump(tester, '/files/trip');
      await tester.drag(
        find.byKey(const ValueKey('row')),
        const Offset(0, -900),
      );
      await tester.pumpAndSettle();
      final before = tester.getTopLeft(find.text('row 25'));
      await open(tester, router, '/view/trip/a.jpg');
      final [folder, file] = [...history];

      Future<void> moveTo((String, Object?) entry) =>
          router.routeInformationProvider.didPushRouteInformation(
            RouteInformation(uri: Uri.parse(entry.$1), state: entry.$2),
          );

      await expectSlidesBack(tester, () => moveTo(folder), file: viewer);
      expect(tester.getTopLeft(find.text('row 25')), before);

      await moveTo(file);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(viewer, findsOneWidget);
      expect(router.state.uri.toString(), '/view/trip/a.jpg');
      expect(router.canPop(), isTrue);
    });

    // The router took the file's entry for a new place and pushed the folder's
    // URL after it, so Back only ever came back to the file.
    testWidgets('Forward to the file adds no entry of its own', (tester) async {
      late final FilePageHistory observer;
      final router = await pump(
        tester,
        '/files/trip',
        beforeApp: (router) {
          observer = FilePageHistory(router);
          tester.binding.addObserver(observer);
        },
      );
      addTearDown(() => tester.binding.removeObserver(observer));
      await open(tester, router, '/view/trip/a.jpg');
      final entries = [...history];

      Future<void> moveTo((String, Object?) entry) async {
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          SystemChannels.navigation.name,
          SystemChannels.navigation.codec.encodeMethodCall(
            MethodCall('pushRouteInformation', {
              'location': entry.$1,
              'state': entry.$2,
            }),
          ),
          (_) {},
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
      }

      await moveTo(entries.first);
      expect(viewer, findsNothing);
      await moveTo(entries.last);
      expect(viewer, findsOneWidget);
      expect(urls(), ['/files/trip', '/view/trip/a.jpg']);

      await moveTo(entries.first);
      expect(viewer, findsNothing);
      expect(urls(), ['/files/trip', '/view/trip/a.jpg']);
    });
  });

  testWidgets('replacing a file keeps the page underneath', (tester) async {
    final router = await pump(tester, '/files/trip');
    await open(tester, router, '/view/trip/a.dat');
    replaceFilePage(router, '/view/trip/b.dat');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(router.state.uri.toString(), '/view/trip/b.dat');
    expect(urls().last, '/view/trip/b.dat');

    await expectSlidesBack(
      tester,
      () => tester.tap(find.byType(BackButton)),
      file: viewer,
    );
    expect(router.state.uri.toString(), '/files/trip');
  });

  testWidgets("the app's /view route shows the file it moves to", (
    tester,
  ) async {
    final view = app.router.configuration.routes
        .whereType<GoRoute>()
        .firstWhere((route) => route.path == '${AppRoutes.viewFile}/:path(.*)');
    final router = await pumpRouted(
      tester,
      initialLocation: '/view/a.dat',
      settle: false,
      routes: [view],
    );
    expect(find.text('a.dat'), findsWidgets);
    router.go('/view/b.dat');
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('b.dat'), findsWidgets);
    expect(find.text('a.dat'), findsNothing);
  });
}
