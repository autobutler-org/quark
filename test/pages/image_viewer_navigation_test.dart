import 'dart:async';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:quark/pages/file_viewer_page.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/image_viewer/current_photo.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_quark_http.dart';
import '../support/pump.dart';
import '../support/test_images.dart';

void main() {
  final bytes = testPng64;

  setUp(() => SharedPreferences.setMockInitialValues({}));

  // #1707: on iOS the route's left-edge back-swipe competed with the photo
  // page view and won near the bezel, so a swipe that started too far left
  // left the viewer instead of turning the page. The viewer refuses that pop
  // and closes itself by hand instead.
  group('back gesture', () {
    /// Pushes the viewer on top of a host page and hands back the route it was
    /// pushed on, so a test can read the disposition the navigator sees.
    Future<(MaterialPageRoute<bool>, Future<bool?>)> pushViewer(
      WidgetTester tester,
    ) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigatorKey,
          home: const Scaffold(body: Text('host')),
        ),
      );

      final route = MaterialPageRoute<bool>(
        builder: (_) => ImageViewerPage(
          bytes: bytes,
          name: 'first.jpg',
          // No relPath: metadata would otherwise go out to the network.
          initialIndex: 1,
          imageCount: 3,
          onLoadImage: (index) async => (bytes, 'next.jpg', null, null),
        ),
      );
      final result = navigatorKey.currentState!.push(route);

      // Decoding the image takes real async before the page is laid out.
      await tester.runAsync(() async {
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await tester.pump();
      });
      await tester.pumpAndSettle();
      return (route, result);
    }

    /// The system back button and the iOS edge swipe both arrive here.
    Future<void> systemBack(WidgetTester tester) async {
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/navigation',
        const JSONMethodCodec().encodeMethodCall(const MethodCall('popRoute')),
        (_) {},
      );
    }

    testWidgets('the viewer route refuses the edge back-swipe', (tester) async {
      final (route, _) = await pushViewer(tester);
      expect(route.popDisposition, RoutePopDisposition.doNotPop);
      expect(route.popGestureEnabled, isFalse);
    });

    testWidgets('a system back still closes the viewer with its result', (
      tester,
    ) async {
      final (_, result) = await pushViewer(tester);
      expect(find.byType(ImageViewerPage), findsOneWidget);

      await systemBack(tester);
      await tester.pumpAndSettle();

      expect(find.byType(ImageViewerPage), findsNothing);
      // The caller gets the list-changed flag, not the null a plain pop sends.
      expect(await result, isFalse);
    });

    testWidgets('the app bar close button still returns the result', (
      tester,
    ) async {
      final (_, result) = await pushViewer(tester);
      await tester.tap(find.byTooltip('Close (Esc)'));
      await tester.pumpAndSettle();

      expect(find.byType(ImageViewerPage), findsNothing);
      expect(await result, isFalse);
    });

    testWidgets('escape still returns the result', (tester) async {
      final (_, result) = await pushViewer(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(find.byType(ImageViewerPage), findsNothing);
      expect(await result, isFalse);
    });
  });

  // #1710: a swipe that arrived while a download was still in flight used to be
  // thrown away, and the page then snapped back to the photo the viewer already
  // had. Navigations coalesce instead — the newest target wins and the earlier
  // ones drop their results.
  group('coalesce', () {
    /// Pumps the viewer on photo 1 of 5, with every load parked on a completer
    /// the test finishes by hand so downloads can be left in flight.
    Future<Map<int, Completer<void>>> pumpViewer(WidgetTester tester) async {
      final gates = <int, Completer<void>>{};
      final page = ImageViewerPage(
        bytes: bytes,
        name: 'photo-0.jpg',
        initialIndex: 0,
        imageCount: 5,
        onLoadImage: (index) async {
          await (gates[index] ??= Completer<void>()).future;
          return (bytes, 'photo-$index.jpg', null, null);
        },
      );
      // Decoding the image takes real async, and it has to be laid out before a
      // gesture can hit it.
      await tester.runAsync(() async {
        await pumpApp(tester, page, brightness: Brightness.light);
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await tester.pump();
      });
      await tester.pumpAndSettle();
      return gates;
    }

    /// Pumps a second of frames. [WidgetTester.pumpAndSettle] cannot be used
    /// once a load is in flight: the pages the finger dragged in show a spinner,
    /// and its animation never settles.
    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> swipeLeft(WidgetTester tester) async {
      await tester.fling(find.byType(PageView), const Offset(-300, 0), 1200);
      await settle(tester);
    }

    testWidgets('a swipe during a download lands on the newest photo', (
      tester,
    ) async {
      final gates = await pumpViewer(tester);

      // Three swipes in a row, none of the downloads answered yet.
      await swipeLeft(tester);
      await swipeLeft(tester);
      await swipeLeft(tester);
      expect(gates.keys.toList()..sort(), [1, 2, 3]);

      // The superseded downloads answer first and must change nothing.
      gates[1]!.complete();
      gates[2]!.complete();
      await settle(tester);
      expect(find.text('1 / 5'), findsOneWidget);

      gates[3]!.complete();
      await settle(tester);
      expect(find.text('4 / 5'), findsOneWidget);
    });

    testWidgets('the newest photo is not snapped back to an older one', (
      tester,
    ) async {
      final gates = await pumpViewer(tester);
      await swipeLeft(tester);
      await swipeLeft(tester);

      gates[2]!.complete();
      await settle(tester);
      gates[1]!.complete();
      await settle(tester);

      expect(find.text('3 / 5'), findsOneWidget);
    });

    testWidgets('repeated next presses step past the in-flight photo', (
      tester,
    ) async {
      final gates = await pumpViewer(tester);
      final next = find.byTooltip('Next (→)');

      await tester.tap(next);
      await settle(tester);
      await tester.tap(next);
      await settle(tester);

      expect(gates.keys.toList()..sort(), [1, 2]);

      gates[1]!.complete();
      gates[2]!.complete();
      await settle(tester);
      expect(find.text('3 / 5'), findsOneWidget);
    });
  });

  // #3357: in a 364-photo library the viewer's counter read "41 / 50", because
  // the total it showed was the size of the page of the list loaded so far.
  group('counter', () {
    Completer<void>? gate;
    late int loaded;
    late int loadMoreCalls;
    late List<int> requested;

    setUp(() => gate = null);

    Future<void> pumpViewer(
      WidgetTester tester, {
      required int initialIndex,
      int? totalCount = 364,
    }) async {
      loaded = 50;
      loadMoreCalls = 0;
      requested = [];
      await tester.runAsync(() async {
        await pumpApp(
          tester,
          ImageViewerPage(
            bytes: bytes,
            name: 'p$initialIndex.jpg',
            initialIndex: initialIndex,
            imageCount: loaded,
            totalCount: totalCount,
            getImageCount: () async => loaded,
            onLoadMore: () async {
              loadMoreCalls++;
              await gate?.future;
              loaded = (loaded + 50).clamp(0, 364);
            },
            onLoadImage: (index) async {
              requested.add(index);
              if (index >= loaded) return (null, '', null, null);
              return (bytes, 'p$index.jpg', null, null);
            },
          ),
          brightness: Brightness.light,
        );
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await tester.pump();
      });
      await tester.pumpAndSettle();
    }

    Future<void> next(WidgetTester tester) async {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('the counter counts the whole library, not the loaded page', (
      tester,
    ) async {
      await pumpViewer(tester, initialIndex: 40);
      expect(find.text('41 / 364'), findsOneWidget);
      expect(find.textContaining('/ 50'), findsNothing);
    });

    testWidgets('without a library total it counts what it was given', (
      tester,
    ) async {
      await pumpViewer(tester, initialIndex: 40, totalCount: null);
      expect(find.text('41 / 50'), findsOneWidget);
    });

    testWidgets('stepping past the loaded page fetches the next one', (
      tester,
    ) async {
      await pumpViewer(tester, initialIndex: 48);
      await next(tester);
      expect(find.text('50 / 364'), findsOneWidget);
      // Within reach of the end of what is loaded, the next page is fetched
      // ahead of the user getting there.
      expect(loadMoreCalls, 1);

      await next(tester);
      expect(requested, [49, 50]);
      expect(find.text('51 / 364'), findsOneWidget);
      expect(find.byTooltip('Next (→)'), findsOneWidget);
    });

    testWidgets('a step past the loaded page waits for it to load', (
      tester,
    ) async {
      gate = Completer<void>();
      await pumpViewer(tester, initialIndex: 49);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      // The page it lands on spins until the photo is in, so it never settles.
      await tester.pump(const Duration(milliseconds: 500));
      expect(requested, isEmpty);
      expect(find.text('50 / 364'), findsOneWidget);

      gate!.complete();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(requested, [50]);
      expect(find.text('51 / 364'), findsOneWidget);
      expect(loadMoreCalls, 1);
    });
  });

  // #3360: the viewer's shortcuts worked when it was opened from the grid but
  // not from a search result, where Esc and f did nothing until clicked.
  group('keyboard', () {
    useFakeQuark();

    late List<String> favoriteRequests;

    setUp(() {
      favoriteRequests = [];
      answerWith((request) {
        switch (request.url.path) {
          case '$apiBasePath/photos/favorite':
            favoriteRequests.add(request.body);
            return http.Response('{"isFavorite": true}', 200);
          case '$apiBasePath/photos/metadata':
            return http.Response('{}', 404);
        }
        return http.Response.bytes(bytes, 200);
      });
    });

    /// Lets the photo decode, which takes real async, then settles.
    Future<void> settle(WidgetTester tester) async {
      await tester.runAsync(() async {
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await tester.pump();
      });
      await tester.pumpAndSettle();
    }

    Future<List<int>> openFromPhotos(
      WidgetTester tester, {
      required bool withSearch,
    }) async {
      final requested = <int>[];
      await pumpApp(
        tester,
        Builder(
          builder: (context) => Scaffold(
            body: Column(
              children: [
                if (withSearch)
                  const TextField(
                    key: ValueKey('search_field'),
                    autofocus: true,
                  ),
                InkWell(
                  key: const ValueKey('tile'),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<bool>(
                      builder: (_) => ImageViewerPage(
                        bytes: bytes,
                        name: 'b.jpg',
                        relPath: 'photos/b.jpg',
                        initialIndex: 1,
                        imageCount: 3,
                        onLoadImage: (index) async {
                          requested.add(index);
                          return (
                            bytes,
                            'p$index.jpg',
                            'photos/p$index.jpg',
                            '',
                          );
                        },
                      ),
                    ),
                  ),
                  child: const SizedBox(width: 100, height: 100),
                ),
              ],
            ),
          ),
        ),
        brightness: Brightness.light,
      );
      if (withSearch) {
        await tester.enterText(find.byKey(const ValueKey('search_field')), 'b');
        expect(
          tester
              .widget<EditableText>(find.byType(EditableText))
              .focusNode
              .hasPrimaryFocus,
          isTrue,
        );
      }
      await tester.tap(find.byKey(const ValueKey('tile')));
      if (withSearch) {
        // What the web engine sends when the closed search input drops the
        // browser's focus, partway into the route's transition.
        await tester.pump(const Duration(milliseconds: 50));
        tester.binding.handleViewFocusChanged(
          ViewFocusEvent(
            viewId: tester.view.viewId,
            state: ViewFocusState.unfocused,
            direction: ViewFocusDirection.undefined,
          ),
        );
      }
      await settle(tester);
      return requested;
    }

    for (final withSearch in [false, true]) {
      final from = withSearch ? 'a search result' : 'the grid';

      group('opened from $from', () {
        testWidgets('Escape closes it', (tester) async {
          await openFromPhotos(tester, withSearch: withSearch);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          expect(find.byType(ImageViewerPage), findsNothing);
        });

        testWidgets('f favorites the photo', (tester) async {
          await openFromPhotos(tester, withSearch: withSearch);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pumpAndSettle();
          expect(favoriteRequests, hasLength(1));
          expect(favoriteRequests.single, contains('photos/b.jpg'));
        });

        testWidgets('the arrow keys navigate', (tester) async {
          final requested = await openFromPhotos(
            tester,
            withSearch: withSearch,
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await settle(tester);
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
          await settle(tester);
          expect(requested, [2, 1]);
        });
      });
    }

    group('opened from Files', () {
      Future<GoRouter> openFromFiles(WidgetTester tester) async {
        final router = await pumpRouted(
          tester,
          initialLocation: '/files',
          brightness: Brightness.light,
          settle: false,
          routes: [
            GoRoute(
              path: '/files',
              builder: (context, _) => Scaffold(
                body: TextButton(
                  onPressed: () => context.go('/view/users/me/a.png'),
                  child: const Text('open'),
                ),
              ),
              routes: [
                GoRoute(
                  path: ':path(.*)',
                  builder: (_, _) => const Scaffold(body: Text('folder')),
                ),
              ],
            ),
            GoRoute(
              path: '/view/:path(.*)',
              builder: (_, state) =>
                  FileViewerPage(filePath: state.pathParameters['path']!),
            ),
          ],
        );
        await tester.tap(find.text('open'));
        await settle(tester);
        return router;
      }

      testWidgets('Escape closes it to the folder', (tester) async {
        await openFromFiles(tester);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byType(ImageViewerPage), findsNothing);
        expect(find.text('folder'), findsOneWidget);
      });

      testWidgets('f favorites the photo', (tester) async {
        await openFromFiles(tester);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(favoriteRequests, hasLength(1));
        expect(favoriteRequests.single, contains('users/me/a.png'));
      });
    });
  });

  // #1708: a photo that failed to load always said "Image no longer available"
  // and gave up. Only a 404 means gone; anything else gets a Retry.
  group('load failure', () {
    Future<List<int>> pumpAndSwipe(
      WidgetTester tester,
      Object error, {
      bool Function()? failing,
    }) async {
      final requested = <int>[];
      await tester.runAsync(() async {
        await pumpApp(
          tester,
          ImageViewerPage(
            bytes: bytes,
            name: 'first.jpg',
            initialIndex: 1,
            imageCount: 3,
            onLoadImage: (index) async {
              requested.add(index);
              if (failing?.call() ?? true) throw error;
              return (bytes, 'p$index.jpg', null, null);
            },
          ),
          brightness: Brightness.light,
        );
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await tester.pump();
      });
      await tester.pumpAndSettle();

      await tester.fling(
        find.byType(InteractiveViewer),
        const Offset(-300, 0),
        1200,
      );
      await tester.pumpAndSettle();
      return requested;
    }

    testWidgets('a transient failure offers a retry', (tester) async {
      final requested = await pumpAndSwipe(
        tester,
        Exception('dropped request'),
      );

      expect(requested, [2]);
      expect(find.text(Errors.message(null, 'load the photo')), findsOneWidget);
      expect(find.widgetWithText(SnackBarAction, 'Retry'), findsOneWidget);
    });

    testWidgets('retry loads the same photo again', (tester) async {
      final requested = await pumpAndSwipe(
        tester,
        Exception('dropped request'),
      );

      await tester.tap(find.widgetWithText(SnackBarAction, 'Retry'));
      await tester.pumpAndSettle();

      expect(requested, [2, 2]);
    });

    // #3486: the failed swipe put the view back on page 1, and a retry that
    // loaded photo 2 left it there, a spinner under a counter reading 3 / 3.
    testWidgets('a retry that loads turns the page to the photo', (
      tester,
    ) async {
      var failing = true;
      await pumpAndSwipe(
        tester,
        Exception('dropped request'),
        failing: () => failing,
      );

      failing = false;
      await tester.tap(find.widgetWithText(SnackBarAction, 'Retry'));
      await tester.pumpAndSettle();

      expect(find.text('3 / 3'), findsOneWidget);
      expect(find.byType(CurrentPhoto), findsOneWidget);
    });

    testWidgets('a 404 says the photo is gone and offers no retry', (
      tester,
    ) async {
      final requested = await pumpAndSwipe(tester, const ApiException(404));

      expect(requested, [2]);
      expect(find.textContaining('no longer there'), findsOneWidget);
      expect(find.widgetWithText(SnackBarAction, 'Retry'), findsNothing);
    });
  });

  // #1710: every navigation was a cold, full-resolution download. The viewer's
  // half of the fix is warming its neighbors and decoding at display size.
  group('prefetch', () {
    Future<void> pumpViewer(
      WidgetTester tester, {
      required List<int> loaded,
      required List<int> prefetched,
      Object? prefetchError,
    }) async {
      await tester.runAsync(() async {
        await pumpApp(
          tester,
          ImageViewerPage(
            bytes: bytes,
            name: 'second.jpg',
            initialIndex: 2,
            imageCount: 5,
            onLoadImage: (index) async {
              loaded.add(index);
              return (bytes, 'other.jpg', null, null);
            },
            onPrefetchImage: (index) async {
              prefetched.add(index);
              if (prefetchError != null) throw prefetchError;
              return null;
            },
          ),
          brightness: Brightness.light,
        );
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await tester.pump();
      });
      await tester.pumpAndSettle();
    }

    testWidgets('opening the viewer warms the neighboring photos', (
      tester,
    ) async {
      final loaded = <int>[];
      final prefetched = <int>[];
      await pumpViewer(tester, loaded: loaded, prefetched: prefetched);

      expect(prefetched..sort(), [1, 3]);
      // The photo on screen was handed in; prefetch must not re-download it.
      expect(loaded, isEmpty);
    });

    testWidgets('navigating warms the next photo along', (tester) async {
      final loaded = <int>[];
      final prefetched = <int>[];
      await pumpViewer(tester, loaded: loaded, prefetched: prefetched);
      prefetched.clear();

      await tester.fling(
        find.byType(InteractiveViewer),
        const Offset(-300, 0),
        1200,
      );
      await tester.pumpAndSettle();

      expect(loaded, [3]);
      expect(prefetched..sort(), [2, 4]);
    });

    testWidgets('a prefetch failure is silent', (tester) async {
      final loaded = <int>[];
      final prefetched = <int>[];
      await pumpViewer(
        tester,
        loaded: loaded,
        prefetched: prefetched,
        prefetchError: Exception('quark went away'),
      );

      expect(prefetched, isNotEmpty);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('the photo decodes at display size, not sensor size', (
      tester,
    ) async {
      await pumpViewer(tester, loaded: [], prefetched: []);

      final image = tester.widget<Image>(find.byType(Image).first);
      expect(image.width, isNull, reason: 'layout size is unchanged');
      final decodeWidth = (image.image as ResizeImage).width;
      expect(decodeWidth, isNotNull);
      expect(
        decodeWidth,
        greaterThan(tester.view.physicalSize.shortestSide / 2),
      );
      expect(
        decodeWidth,
        lessThanOrEqualTo(tester.view.physicalSize.longestSide),
      );
    });

    testWidgets('zooming in swaps to the full-resolution decode', (
      tester,
    ) async {
      await pumpViewer(tester, loaded: [], prefetched: []);
      expect(
        tester.widget<Image>(find.byType(Image).first).image,
        isA<ResizeImage>(),
      );

      final center = tester.getCenter(find.byType(InteractiveViewer));
      final left = await tester.startGesture(center - const Offset(20, 0));
      final right = await tester.startGesture(center + const Offset(20, 0));
      await left.moveBy(const Offset(-120, 0));
      await right.moveBy(const Offset(120, 0));
      await tester.pump();

      expect(
        tester.widget<Image>(find.byType(Image).first).image,
        isA<MemoryImage>(),
      );

      await left.up();
      await right.up();
      await tester.pumpAndSettle();
    });
  });

  // #2607: the viewer slides to the next photo and turns a rotated one, and
  // under reduced motion it does neither: the page and the rotation land on
  // the first frame.
  group('reduced motion', () {
    Future<void> pumpViewer(WidgetTester tester, {String? relPath}) => pumpApp(
      tester,
      ImageViewerPage(
        bytes: bytes,
        name: 'first.jpg',
        relPath: relPath,
        initialIndex: 1,
        imageCount: 3,
        onLoadImage: (index) async => (bytes, 'photo$index.jpg', null, null),
      ),
      size: const Size(1400, 900),
      brightness: Brightness.light,
    );

    double page(WidgetTester tester) =>
        tester.widget<PageView>(find.byType(PageView)).controller!.page!;

    Animation<double> rotation(WidgetTester tester) =>
        tester.widget<CurrentPhoto>(find.byType(CurrentPhoto)).rotation;

    testWidgets('the next chevron slides to the next photo', (tester) async {
      await pumpViewer(tester);

      await tester.tap(find.byTooltip('Next (→)'));
      await tester.pump();
      expect(page(tester), 1, reason: 'the slide has only begun');

      await tester.pumpAndSettle();
      expect(page(tester), 2);
    });

    testWidgets('the next chevron jumps under reduced motion', (tester) async {
      reduceMotion(tester);
      await pumpViewer(tester);

      await tester.tap(find.byTooltip('Next (→)'));
      await tester.pump();
      expect(page(tester), 2);
    });

    testWidgets('the arrow key jumps under reduced motion', (tester) async {
      reduceMotion(tester);
      await pumpViewer(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(page(tester), 0);
    });

    testWidgets('rotating turns the photo', (tester) async {
      await pumpViewer(tester, relPath: 'Photos/first.jpg');

      await tester.tap(find.byIcon(QuarkIcons.rotate_90_degrees_cw_outlined));
      await tester.pump();
      expect(rotation(tester).isAnimating, isTrue);
      await tester.pumpAndSettle();
    });

    testWidgets('rotating lands at once under reduced motion', (tester) async {
      reduceMotion(tester);
      await pumpViewer(tester, relPath: 'Photos/first.jpg');

      await tester.tap(find.byIcon(QuarkIcons.rotate_90_degrees_cw_outlined));
      await tester.pump();
      expect(rotation(tester).isCompleted, isTrue);
      await tester.pumpAndSettle();
    });
  });

  // #3428: videos sit in the Photos grid beside photos, so swiping through the
  // viewer reaches them in grid order. A video's page offers to play it and
  // never downloads its bytes as a photo.
  group('video', () {
    final clip = Uri.parse(
      'https://quark.local$apiBasePath/files/media?p=clip.mp4',
    );

    testWidgets('a step onto a video shows its play card and loads no photo', (
      tester,
    ) async {
      final loaded = <int>[];
      final played = <(Uri, String)>[];
      await tester.runAsync(() async {
        await pumpApp(
          tester,
          ImageViewerPage(
            bytes: bytes,
            name: 'first.jpg',
            imageCount: 3,
            onLoadImage: (index) async {
              loaded.add(index);
              return (bytes, '$index.jpg', null, null);
            },
            videoAt: (index) =>
                index == 1 ? (url: clip, name: 'clip.mp4') : null,
            playVideo: (context, url, name) async => played.add((url, name)),
          ),
          brightness: Brightness.light,
        );
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await tester.pump();
      });
      await tester.pumpAndSettle();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();

      expect(loaded, isEmpty);
      expect(
        find.byKey(const ValueKey('image_viewer_video_play')),
        findsOneWidget,
      );
      expect(find.text('clip.mp4'), findsWidgets);
      // Rotating, favoriting and the photo's menu are a photo's.
      expect(find.byTooltip('Rotate'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('image_viewer_video_play')));
      await tester.pumpAndSettle();
      expect(played, [(clip, 'clip.mp4')]);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(loaded, [2]);
      expect(
        find.byKey(const ValueKey('image_viewer_video_play')),
        findsNothing,
      );
    });

    testWidgets(
      'a step onto an unloaded video shows its play card once its page loads (#4564)',
      (tester) async {
        var pageLoaded = false;
        final loaded = <int>[];
        await tester.runAsync(() async {
          await pumpApp(
            tester,
            ImageViewerPage(
              bytes: bytes,
              name: 'first.jpg',
              imageCount: 3,
              onLoadImage: (index) async {
                loaded.add(index);
                if (index == 1) {
                  pageLoaded = true;
                  return (null, 'clip.mp4', 'clip.mp4', null);
                }
                return (bytes, '$index.jpg', null, null);
              },
              videoAt: (index) => index == 1 && pageLoaded
                  ? (url: clip, name: 'clip.mp4')
                  : null,
              playVideo: (context, url, name) async {},
            ),
            brightness: Brightness.light,
          );
          await Future<void>.delayed(const Duration(milliseconds: 200));
          await tester.pump();
        });
        await tester.pumpAndSettle();

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();

        expect(loaded, [1]);
        expect(
          find.byKey(const ValueKey('image_viewer_video_play')),
          findsOneWidget,
        );
        expect(find.text('clip.mp4'), findsWidgets);
        expect(find.byType(SnackBar), findsNothing);
      },
    );
  });
}
