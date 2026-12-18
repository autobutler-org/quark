/// Tests for [QuarkComicView]: every layout mode at both viewports, tap/swipe/
/// keyboard turns, reduced motion, zoom disabling turn taps, right-to-left
/// manga reversal, preloading ahead, and the pre-decode byte-limit guard.
library;

import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Performs a single tap and advances past Flutter's double-tap disambiguation
/// window so [GestureDetector.onTapUp] resolves.
Future<void> _singleTapAt(WidgetTester tester, Offset position) async {
  await tester.tapAt(position);
  await tester.pump(kDoubleTapTimeout + const Duration(milliseconds: 20));
  await tester.pumpAndSettle();
}

Widget _fakePage(BuildContext context, int page, {double height = 400}) =>
    SizedBox(
      height: height,
      child: Center(child: Text('Comic Page $page')),
    );

void main() {
  group('QuarkComicView states and theme', () {
    testWidgets('shows QuarkLoader while loading', (tester) async {
      await pumpAt(
        tester,
        QuarkComicView(pageCount: 0, isLoading: true, pageBuilder: _fakePage),
      );
      expect(find.byType(QuarkLoader), findsOneWidget);
      expect(find.text('This comic has no pages to show'), findsNothing);
    });

    testWidgets('renders error state and fires onRetry', (tester) async {
      final retries = <String>[];
      await pumpAt(
        tester,
        QuarkComicView(
          pageCount: 0,
          error: 'Comic damaged',
          onRetry: () => retries.add('retry'),
          pageBuilder: _fakePage,
        ),
      );
      expect(find.text('Comic damaged'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('comic_view_retry')));
      await tester.pump();
      expect(retries, ['retry']);
    });

    testWidgets('shows empty state when pageCount is zero', (tester) async {
      await pumpAt(
        tester,
        QuarkComicView(pageCount: 0, pageBuilder: _fakePage),
      );
      expect(find.text('This comic has no pages to show'), findsOneWidget);
    });

    for (final (label, brightness, tokens) in [
      ('dark', Brightness.dark, QuarkTokens.dark),
      ('light', Brightness.light, QuarkTokens.light),
    ]) {
      testWidgets('$label: background color comes from QuarkTokens', (
        tester,
      ) async {
        await pumpAt(
          tester,
          QuarkComicView(pageCount: 3, pageBuilder: _fakePage),
          brightness: brightness,
        );
        expect(tester.takeException(), isNull);
        final box = tester.widget<ColoredBox>(
          find.byKey(const ValueKey('comic_view')),
        );
        expect(box.color, tokens.background);
      });
    }
  });

  group('QuarkComicView layouts at both viewports', () {
    testBothViewports('singlePage lays out cleanly without overflow', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        QuarkComicView(
          pageCount: 4,
          layoutMode: ComicLayoutMode.singlePage,
          pageBuilder: _fakePage,
        ),
        size: size,
      );
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('comic_page_0')), findsOneWidget);
      expect(find.text('Comic Page 0'), findsOneWidget);
    });

    testBothViewports('fitWidth renders vertical scroll container cleanly', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        QuarkComicView(
          pageCount: 3,
          layoutMode: ComicLayoutMode.fitWidth,
          pageBuilder: (context, page) =>
              _fakePage(context, page, height: 1400),
        ),
        size: size,
      );
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('comic_fit_width_scroll_0')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('comic_page_0')), findsOneWidget);
    });

    testBothViewports(
      'twoPage shows solo cover and side-by-side spreads on wide screens',
      (tester, size) async {
        final controller = QuarkComicViewController();
        await pumpAt(
          tester,
          QuarkComicView(
            pageCount: 5,
            layoutMode: ComicLayoutMode.twoPage,
            controller: controller,
            pageBuilder: _fakePage,
          ),
          size: size,
        );
        expect(tester.takeException(), isNull);
        // Cover (page 0) is always alone on both narrow and wide viewports.
        expect(find.byKey(const ValueKey('comic_page_0')), findsOneWidget);
        expect(find.byKey(const ValueKey('comic_page_1')), findsNothing);

        // Advance to next spread.
        controller.nextPage();
        await tester.pumpAndSettle();
        if (size.width >= QuarkComicView.twoPageBreakpoint) {
          expect(find.byKey(const ValueKey('comic_page_1')), findsOneWidget);
          expect(find.byKey(const ValueKey('comic_page_2')), findsOneWidget);
          final left1 = tester.getTopLeft(
            find.byKey(const ValueKey('comic_page_1')),
          );
          final left2 = tester.getTopLeft(
            find.byKey(const ValueKey('comic_page_2')),
          );
          expect(left1.dx, lessThan(left2.dx));
        } else {
          // Narrow viewport falls back to single page.
          expect(find.byKey(const ValueKey('comic_page_1')), findsOneWidget);
          expect(find.byKey(const ValueKey('comic_page_2')), findsNothing);
        }
      },
    );

    testBothViewports('continuous lays out vertical strip cleanly', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        QuarkComicView(
          pageCount: 4,
          layoutMode: ComicLayoutMode.continuous,
          pageBuilder: _fakePage,
        ),
        size: size,
      );
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('comic_continuous_list')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('comic_page_0')), findsOneWidget);
    });
  });

  group('QuarkComicView navigation, zoom, RTL, preload, and size guard', () {
    testWidgets('tap zones turn pages and middle third calls onCenterTap', (
      tester,
    ) async {
      final pages = <int>[];
      final centerTaps = <String>[];
      await pumpAt(
        tester,
        QuarkComicView(
          pageCount: 4,
          pageBuilder: _fakePage,
          onPageChanged: pages.add,
          onCenterTap: () => centerTaps.add('center'),
        ),
      );
      final rect = tester.getRect(find.byKey(const ValueKey('comic_view')));

      // Center tap toggles bars, does not turn page.
      await _singleTapAt(tester, rect.center);
      expect(centerTaps, ['center']);
      expect(pages, isEmpty);

      // Right third advances to page 1.
      await _singleTapAt(tester, Offset(rect.right - 20, rect.center.dy));
      expect(pages, [1]);

      // Left third goes back to page 0.
      await _singleTapAt(tester, Offset(rect.left + 20, rect.center.dy));
      expect(pages, [1, 0]);
    });

    testWidgets('swipe and keyboard keys turn pages', (tester) async {
      final pages = <int>[];
      await pumpAt(
        tester,
        QuarkComicView(
          pageCount: 5,
          pageBuilder: _fakePage,
          onPageChanged: pages.add,
        ),
      );

      // Swipe left advances to page 1.
      await tester.fling(
        find.byKey(const ValueKey('comic_view')),
        const Offset(-400, 0),
        1000,
      );
      await tester.pumpAndSettle();
      expect(pages, [1]);

      // ArrowRight advances to page 2.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(pages, [1, 2]);

      // Space advances to page 3.
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(pages, [1, 2, 3]);

      // PageDown advances to page 4.
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pumpAndSettle();
      expect(pages, [1, 2, 3, 4]);

      // ArrowLeft returns to page 3.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(pages, [1, 2, 3, 4, 3]);

      // Shift+Space returns to page 2.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(pages, [1, 2, 3, 4, 3, 2]);

      // PageUp returns to page 1.
      await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
      await tester.pumpAndSettle();
      expect(pages, [1, 2, 3, 4, 3, 2, 1]);
    });

    testWidgets('honors reduced motion when turning pages', (tester) async {
      final pages = <int>[];
      await pumpAt(
        tester,
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: QuarkComicView(
            pageCount: 3,
            pageBuilder: _fakePage,
            onPageChanged: pages.add,
          ),
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(pages, [1]);
      expect(find.byKey(const ValueKey('comic_page_1')), findsOneWidget);
    });

    testWidgets('double-tap zoom ignores turn taps until zoomed out', (
      tester,
    ) async {
      final pages = <int>[];
      await pumpAt(
        tester,
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: QuarkComicView(
            pageCount: 4,
            pageBuilder: _fakePage,
            onPageChanged: pages.add,
          ),
        ),
      );
      final rect = tester.getRect(find.byKey(const ValueKey('comic_view')));

      // Double-tap to zoom in.
      await tester.tapAt(rect.center);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(rect.center);
      await tester.pumpAndSettle();
      final zoomedViewer = tester.widget<InteractiveViewer>(
        find.byType(InteractiveViewer),
      );
      expect(
        zoomedViewer.transformationController!.value.getMaxScaleOnAxis(),
        greaterThan(1.5),
      );

      // Tapping right third while zoomed in must NOT turn the page.
      await _singleTapAt(tester, Offset(rect.right - 20, rect.center.dy));
      expect(pages, isEmpty);

      // Double-tap again to zoom out.
      await tester.tapAt(rect.center);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(rect.center);
      await tester.pumpAndSettle();
      expect(
        zoomedViewer.transformationController!.value.getMaxScaleOnAxis(),
        closeTo(1.0, 0.01),
      );

      // Now right third tap turns the page.
      await _singleTapAt(tester, Offset(rect.right - 20, rect.center.dy));
      expect(pages, [1]);
    });

    testBothViewports(
      'right-to-left reverses tap areas, swipe, arrows, and 2-page spread order',
      (tester, size) async {
        final pages = <int>[];
        await pumpAt(
          tester,
          QuarkComicView(
            pageCount: 5,
            layoutMode: ComicLayoutMode.twoPage,
            rightToLeft: true,
            pageBuilder: _fakePage,
            onPageChanged: pages.add,
          ),
          size: size,
        );
        final rect = tester.getRect(find.byKey(const ValueKey('comic_view')));

        // In RTL, tapping LEFT third advances from cover (0) to spread 1 (page 1).
        await _singleTapAt(tester, Offset(rect.left + 20, rect.center.dy));
        expect(pages, [1]);

        if (size.width >= QuarkComicView.twoPageBreakpoint) {
          // On wide screens in RTL, page 2 sits to the LEFT of page 1.
          final left1 = tester.getTopLeft(
            find.byKey(const ValueKey('comic_page_1')),
          );
          final left2 = tester.getTopLeft(
            find.byKey(const ValueKey('comic_page_2')),
          );
          expect(left2.dx, lessThan(left1.dx));
        }

        // In RTL, dragging RIGHT advances to the next spread.
        await tester.drag(
          find.byKey(const ValueKey('comic_view')),
          Offset(size.width * 0.6, 0),
        );
        await tester.pumpAndSettle();
        expect(pages.length, 2);

        // In RTL, ArrowRight goes back.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expect(pages.last, 1);

        // In RTL, tapping RIGHT third returns to cover (0).
        await _singleTapAt(tester, Offset(rect.right - 20, rect.center.dy));
        expect(pages.last, 0);
      },
    );

    testWidgets('preloads next page ahead on open and turn', (tester) async {
      final preloaded = <int>[];
      final controller = QuarkComicViewController();
      await pumpAt(
        tester,
        QuarkComicView(
          pageCount: 4,
          controller: controller,
          pageBuilder: _fakePage,
          onPreloadPage: preloaded.add,
        ),
      );
      await tester.pump();
      expect(preloaded, [1]);

      controller.nextPage();
      await tester.pumpAndSettle();
      expect(preloaded, [1, 2]);
    });

    testWidgets('refuses oversized page before invoking pageBuilder', (
      tester,
    ) async {
      final built = <int>[];
      await pumpAt(
        tester,
        QuarkComicView(
          pageCount: 2,
          maxImageBytes: 1024,
          pageSizeBytes: (page) => page == 0 ? 4096 : 512,
          pageBuilder: (context, page) {
            built.add(page);
            return _fakePage(context, page);
          },
        ),
      );
      expect(built, isNot(contains(0)));
      expect(
        find.byKey(const ValueKey('comic_page_too_large_0')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('comic_page_0')), findsNothing);
    });
  });
}
