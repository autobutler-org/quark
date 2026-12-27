import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  /// Tests for [QuarkComicView]: every layout mode at both viewports, tap/swipe/
  /// keyboard turns, reduced motion, zoom disabling turn taps, right-to-left
  /// manga reversal, preloading ahead, and the pre-decode byte-limit guard.
  group('QuarkComicView', () {
    /// Performs a single tap and advances past Flutter's double-tap disambiguation
    /// window so [GestureDetector.onTapUp] resolves.
    Future<void> singleTapAt(WidgetTester tester, Offset position) async {
      await tester.tapAt(position);
      await tester.pump(kDoubleTapTimeout + const Duration(milliseconds: 20));
      await tester.pumpAndSettle();
    }

    Widget fakePage(BuildContext context, int page, {double height = 400}) =>
        SizedBox(
          height: height,
          child: Center(child: Text('Comic Page $page')),
        );

    group('QuarkComicView states and theme', () {
      testWidgets('shows QuarkLoader while loading', (tester) async {
        await pumpAt(
          tester,
          QuarkComicView(pageCount: 0, isLoading: true, pageBuilder: fakePage),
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
            pageBuilder: fakePage,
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
          QuarkComicView(pageCount: 0, pageBuilder: fakePage),
        );
        expect(find.text('This comic has no pages to show'), findsOneWidget);
      });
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
            pageBuilder: fakePage,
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
                fakePage(context, page, height: 1400),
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
              pageBuilder: fakePage,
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
            pageBuilder: fakePage,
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
            pageBuilder: fakePage,
            onPageChanged: pages.add,
            onCenterTap: () => centerTaps.add('center'),
          ),
        );
        final rect = tester.getRect(find.byKey(const ValueKey('comic_view')));

        // Center tap toggles bars, does not turn page.
        await singleTapAt(tester, rect.center);
        expect(centerTaps, ['center']);
        expect(pages, isEmpty);

        // Right third advances to page 1.
        await singleTapAt(tester, Offset(rect.right - 20, rect.center.dy));
        expect(pages, [1]);

        // Left third goes back to page 0.
        await singleTapAt(tester, Offset(rect.left + 20, rect.center.dy));
        expect(pages, [1, 0]);
      });

      testWidgets('swipe and keyboard keys turn pages', (tester) async {
        final pages = <int>[];
        await pumpAt(
          tester,
          QuarkComicView(
            pageCount: 5,
            pageBuilder: fakePage,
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
              pageBuilder: fakePage,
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
              pageBuilder: fakePage,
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
        await singleTapAt(tester, Offset(rect.right - 20, rect.center.dy));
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
        await singleTapAt(tester, Offset(rect.right - 20, rect.center.dy));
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
              pageBuilder: fakePage,
              onPageChanged: pages.add,
            ),
            size: size,
          );
          final rect = tester.getRect(find.byKey(const ValueKey('comic_view')));

          // In RTL, tapping LEFT third advances from cover (0) to spread 1 (page 1).
          await singleTapAt(tester, Offset(rect.left + 20, rect.center.dy));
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
          await singleTapAt(tester, Offset(rect.right - 20, rect.center.dy));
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
            pageBuilder: fakePage,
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
              return fakePage(context, page);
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
  });

  /// Full-screen zoomable viewer for a picture from a book (#4877): zoom/pan
  /// via InteractiveViewer, alt-text caption, close button and Escape, theme
  /// tokens, and narrow/wide layouts.
  group('QuarkBookPictureViewer', () {
    late int closed;

    setUp(() => closed = 0);

    Widget viewer({String caption = 'A map of Treasure Island.'}) =>
        QuarkBookPictureViewer(
          caption: caption,
          onClose: () => closed++,
          child: const SizedBox(
            key: ValueKey('picture'),
            width: 240,
            height: 160,
            child: ColoredBox(color: Colors.grey),
          ),
        );

    testBothViewports('shows the picture and its alt-text caption cleanly', (
      tester,
      size,
    ) async {
      await pumpAt(tester, viewer(), size: size);

      expect(find.byKey(const ValueKey('book_picture_viewer')), findsOneWidget);
      expect(find.byKey(const ValueKey('book_picture_close')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('book_picture_interactive')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('book_picture_caption')),
        findsOneWidget,
      );
      expect(find.text('A map of Treasure Island.'), findsOneWidget);
      expect(find.byKey(const ValueKey('picture')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('omits the caption strip when alt text is empty', (
      tester,
    ) async {
      await pumpAt(tester, viewer(caption: '   '), size: narrowViewport);

      expect(find.byKey(const ValueKey('book_picture_caption')), findsNothing);
      expect(find.byKey(const ValueKey('picture')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testBothViewports('bounds a long caption without overflowing', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        viewer(
          caption: 'Detailed description of the engraved frontispiece. ' * 20,
        ),
        size: size,
      );

      final captionRect = tester.getRect(
        find.byKey(const ValueKey('book_picture_caption')),
      );
      expect(
        captionRect.height,
        lessThanOrEqualTo(
          size.height * QuarkBookPictureViewer.maxCaptionHeightFactor + 2,
        ),
      );
      expect(tester.takeException(), isNull);
    });

    testLargeText('survives 200% text scale without overflow', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        viewer(
          caption: 'Detailed description of the engraved frontispiece. ' * 10,
        ),
        size: size,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('Close button and Escape call onClose', (tester) async {
      await pumpAt(tester, viewer(), size: narrowViewport);

      await tester.tap(find.byKey(const ValueKey('book_picture_close')));
      expect(closed, 1);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(closed, 2);
    });

    testWidgets('double-tap zooms in and double-tap again resets to 1x', (
      tester,
    ) async {
      await pumpAt(tester, viewer(), size: wideViewport);

      final interactive = find.byKey(
        const ValueKey('book_picture_interactive'),
      );
      final center = tester.getCenter(interactive);
      InteractiveViewer widget() => tester.widget<InteractiveViewer>(
        find.descendant(
          of: interactive,
          matching: find.byType(InteractiveViewer),
        ),
      );

      expect(widget().transformationController!.value.getMaxScaleOnAxis(), 1.0);

      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      expect(
        widget().transformationController!.value.getMaxScaleOnAxis(),
        closeTo(QuarkBookPictureViewer.doubleTapScale, 0.01),
      );

      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      expect(
        widget().transformationController!.value.getMaxScaleOnAxis(),
        closeTo(1.0, 0.01),
      );
    });

    testWidgets('does not dim the picture widget', (tester) async {
      await pumpAt(tester, viewer(), brightness: Brightness.dark);
      final opacities = tester.widgetList<Opacity>(
        find.ancestor(
          of: find.byKey(const ValueKey('picture')),
          matching: find.byType(Opacity),
        ),
      );
      expect(opacities.every((o) => o.opacity == 1.0), isTrue);
    });

    for (final (label, brightness, tokens) in [
      ('dark', Brightness.dark, QuarkTokens.dark),
      ('light', Brightness.light, QuarkTokens.light),
    ]) {
      testWidgets('$label: backdrop comes from the theme tokens', (
        tester,
      ) async {
        await pumpAt(tester, viewer(), brightness: brightness);

        final box = tester.widget<ColoredBox>(
          find.byKey(const ValueKey('book_picture_viewer')),
        );
        expect(box.color, tokens.background);
        expect(tester.takeException(), isNull);
      });
    }

    testBothViewports('meets the tap target guidelines', (tester, size) async {
      await pumpAt(tester, viewer(), size: size);
      await expectTapTargetGuidelines(tester);
    });
  });
}
