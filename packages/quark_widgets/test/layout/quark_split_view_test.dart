// The sidebar-plus-content layout, and the one breakpoint the app collapses
// at.
//
// The narrow cases are the point of the file: the photos view rendered
// nothing at all below 900px because its collapsed sidebar ended in an
// `Expanded` inside a sliver (#1599), so every case here checks that the
// sidebar and the content are both actually on screen, not merely that
// nothing threw.
import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// A sidebar tall enough to need scrolling, and a content list long enough
/// that the collapsed layout has something to scroll past.
Widget buildSplitView({
  bool isSidebarOpen = true,
  VoidCallback? onToggleSidebar,
  ScrollController? controller,
  Key? collapsedSidebarKey,
}) {
  return QuarkSplitView(
    isSidebarOpen: isSidebarOpen,
    onToggleSidebar: onToggleSidebar,
    controller: controller,
    collapsedSidebarKey: collapsedSidebarKey,
    sidebar: const Column(
      mainAxisSize: MainAxisSize.min,
      children: [Text('Albums'), SizedBox(height: 200)],
    ),
    slivers: [
      SliverList.builder(
        itemCount: 30,
        itemBuilder: (context, index) =>
            SizedBox(height: 48, child: Text('row $index')),
      ),
    ],
  );
}

void main() {
  testWidgets('wide lays the sidebar out as a pane beside the content', (
    tester,
  ) async {
    await pumpAt(tester, buildSplitView(), size: wideViewport);

    expect(tester.takeException(), isNull);
    expect(find.text('Albums'), findsOneWidget);
    final pane = tester.getRect(
      find.byKey(const ValueKey('split_view_sidebar')),
    );
    expect(pane.width, QuarkSplitView.defaultSidebarWidth);
    expect(pane.left, 0);
    // The content starts after the pane and its divider, not under it.
    expect(
      tester.getRect(find.text('row 0')).left,
      greaterThanOrEqualTo(pane.right),
    );
  });

  testWidgets('narrow stacks the sidebar above the content, full width', (
    tester,
  ) async {
    await pumpAt(tester, buildSplitView(), size: narrowViewport);

    expect(tester.takeException(), isNull);
    expect(find.text('Albums'), findsOneWidget);
    final sidebar = tester.getRect(
      find.byKey(const ValueKey('split_view_sidebar')),
    );
    expect(sidebar.width, narrowViewport.width);
    expect(
      tester.getRect(find.text('row 0')).top,
      greaterThanOrEqualTo(sidebar.bottom),
    );
  });

  testWidgets('narrow scrolls the sidebar away with the content', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await pumpAt(
      tester,
      buildSplitView(controller: controller),
      size: narrowViewport,
    );

    // One scroll view, so the sidebar is above the content rather than
    // stealing height from it.
    expect(find.byType(CustomScrollView), findsOneWidget);
    controller.jumpTo(300);
    await tester.pump();

    expect(find.text('Albums'), findsNothing);
    expect(find.text('row 5'), findsOneWidget);
  });

  testWidgets('narrow hides the sidebar when the caller closes it', (
    tester,
  ) async {
    await pumpAt(
      tester,
      buildSplitView(isSidebarOpen: false),
      size: narrowViewport,
    );

    expect(find.text('Albums'), findsNothing);
    expect(find.byKey(const ValueKey('split_view_sidebar')), findsNothing);
    expect(find.text('row 0'), findsOneWidget);
  });

  testWidgets('wide keeps the sidebar even when the caller closes it', (
    tester,
  ) async {
    await pumpAt(
      tester,
      buildSplitView(isSidebarOpen: false),
      size: wideViewport,
    );

    // isSidebarOpen is about the collapsed layout; the pane is not optional.
    expect(find.text('Albums'), findsOneWidget);
  });

  testWidgets('reports a toggle rather than holding the state itself', (
    tester,
  ) async {
    final events = <String>[];
    await pumpAt(
      tester,
      buildSplitView(onToggleSidebar: () => events.add('toggle')),
      size: narrowViewport,
    );

    await tester.tap(find.byKey(const ValueKey('split_view_toggle')));
    await tester.pump();

    expect(events, ['toggle']);
    // Nothing moved: the caller owns isSidebarOpen.
    expect(find.text('Albums'), findsOneWidget);
  });

  testWidgets('offers no toggle when the caller supplies no callback', (
    tester,
  ) async {
    await pumpAt(tester, buildSplitView(), size: narrowViewport);

    expect(find.byKey(const ValueKey('split_view_toggle')), findsNothing);
  });

  testWidgets('offers no toggle in the wide layout', (tester) async {
    await pumpAt(
      tester,
      buildSplitView(onToggleSidebar: () {}),
      size: wideViewport,
    );

    expect(find.byKey(const ValueKey('split_view_toggle')), findsNothing);
  });

  testWidgets('the toggle names itself', (tester) async {
    await pumpAt(
      tester,
      buildSplitView(onToggleSidebar: () {}),
      size: narrowViewport,
    );

    for (final button in tester.widgetList<IconButton>(
      find.byType(IconButton),
    )) {
      expect(button.tooltip, isNotNull, reason: 'an icon alone says nothing');
    }
  });

  testWidgets('hands the collapsed sidebar a key the caller can measure', (
    tester,
  ) async {
    final navKey = GlobalKey();
    await pumpAt(
      tester,
      buildSplitView(collapsedSidebarKey: navKey),
      size: narrowViewport,
    );

    final box = navKey.currentContext!.findRenderObject() as RenderBox?;
    expect(
      box,
      isNotNull,
      reason: 'the key has to land on a box, not a sliver',
    );
    expect(box!.hasSize, isTrue);
    expect(box.size.height, greaterThan(0));
  });

  testWidgets('crossing the breakpoint keeps laying out, both ways', (
    tester,
  ) async {
    await pumpAt(tester, buildSplitView(), size: wideViewport);
    expect(tester.takeException(), isNull);

    tester.view.physicalSize = narrowViewport;
    await tester.pump();
    expect(tester.takeException(), isNull, reason: 'wide to narrow');
    expect(find.text('Albums'), findsOneWidget);

    tester.view.physicalSize = wideViewport;
    await tester.pump();
    expect(tester.takeException(), isNull, reason: 'narrow to wide');
    expect(find.text('Albums'), findsOneWidget);
  });

  testWidgets('honors a sidebar width of the caller\'s choosing', (
    tester,
  ) async {
    await pumpAt(
      tester,
      QuarkSplitView(
        sidebarWidth: 360,
        physics: const AlwaysScrollableScrollPhysics(),
        sidebar: const Text('Albums'),
        slivers: [
          SliverList.builder(
            itemCount: 3,
            itemBuilder: (context, index) => Text('row $index'),
          ),
        ],
      ),
      size: wideViewport,
    );

    expect(
      tester.getRect(find.byKey(const ValueKey('split_view_sidebar'))).width,
      360,
    );
    expect(
      tester.widget<CustomScrollView>(find.byType(CustomScrollView)).physics,
      isA<AlwaysScrollableScrollPhysics>(),
      reason: 'the physics the caller passed have to reach the scroll view',
    );
  });

  testWidgets('isCollapsed answers for the window it is asked about', (
    tester,
  ) async {
    late bool narrow;
    late double narrowContent;
    await pumpAt(
      tester,
      Builder(
        builder: (context) {
          narrow = QuarkSplitView.isCollapsed(context);
          narrowContent = QuarkSplitView.contentWidthOf(context);
          return const SizedBox();
        },
      ),
      size: narrowViewport,
    );
    expect(narrow, isTrue);
    expect(
      narrowContent,
      narrowViewport.width,
      reason: 'the collapsed content pane is the whole window',
    );

    late bool wide;
    late double wideContent;
    await pumpAt(
      tester,
      Builder(
        builder: (context) {
          wide = QuarkSplitView.isCollapsed(context);
          wideContent = QuarkSplitView.contentWidthOf(context);
          return const SizedBox();
        },
      ),
      size: wideViewport,
    );
    expect(wide, isFalse);
    expect(
      wideContent,
      wideViewport.width -
          QuarkSplitView.defaultSidebarWidth -
          QuarkResizablePane.handleWidth,
      reason: 'the pane and its handle come off the content width',
    );
  });

  testWidgets('contentWidthOf follows the sidebar width and collapse', (
    tester,
  ) async {
    late double resized;
    late double collapsed;
    late double clamped;
    await pumpAt(
      tester,
      Builder(
        builder: (context) {
          resized = QuarkSplitView.contentWidthOf(context, sidebarWidth: 400);
          collapsed = QuarkSplitView.contentWidthOf(
            context,
            sidebarWidth: 400,
            isSidebarCollapsed: true,
          );
          clamped = QuarkSplitView.contentWidthOf(context, sidebarWidth: 900);
          return const SizedBox();
        },
      ),
      size: wideViewport,
    );
    const handle = QuarkResizablePane.handleWidth;
    expect(resized, wideViewport.width - 400 - handle);
    expect(collapsed, wideViewport.width - handle);
    expect(
      clamped,
      wideViewport.width - QuarkResizablePane.defaultMaxWidth - handle,
    );
  });

  /// A wide split view whose sidebar width and collapsed flag live in a
  /// StatefulBuilder, the way the photos page holds them (#4294).
  Widget resizable(List<String> events) {
    var width = QuarkSplitView.defaultSidebarWidth;
    var collapsed = false;
    return StatefulBuilder(
      builder: (context, setState) => QuarkSplitView(
        sidebarWidth: width,
        isSidebarCollapsed: collapsed,
        onSidebarWidthChanged: (w) => setState(() {
          events.add('width ${w.round()}');
          width = w;
        }),
        onSidebarCollapsedChanged: (c) => setState(() {
          events.add('collapsed $c');
          collapsed = c;
        }),
        sidebar: const Text('Albums'),
        slivers: [
          SliverList.builder(
            itemCount: 3,
            itemBuilder: (context, index) => Text('row $index'),
          ),
        ],
      ),
    );
  }

  testWidgets('wide: dragging the handle resizes the sidebar', (tester) async {
    final events = <String>[];
    await pumpAt(tester, resizable(events), size: wideViewport);

    await tester.drag(
      find.byKey(const ValueKey('resizable_pane_handle_split_view')),
      const Offset(40, 0),
    );
    await tester.pumpAndSettle();

    expect(
      tester.getRect(find.byKey(const ValueKey('split_view_sidebar'))).width,
      QuarkSplitView.defaultSidebarWidth + 40,
    );
    expect(events.last, 'width 320');
  });

  testWidgets('wide: the toggle hides and shows the sidebar', (tester) async {
    final events = <String>[];
    await pumpAt(tester, resizable(events), size: wideViewport);

    expect(find.byTooltip('Hide sidebar'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('split_view_toggle')));
    await tester.pumpAndSettle();
    expect(find.text('Albums'), findsNothing);
    expect(find.byTooltip('Show sidebar'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('split_view_toggle')));
    await tester.pumpAndSettle();
    expect(find.text('Albums'), findsOneWidget);
    expect(events, ['collapsed true', 'collapsed false']);
  });

  testWidgets('narrow: no handle, whatever the caller supplies', (
    tester,
  ) async {
    await pumpAt(tester, resizable([]), size: narrowViewport);

    expect(find.byType(QuarkResizablePane), findsNothing);
    expect(find.byKey(const ValueKey('split_view_toggle')), findsNothing);
    expect(find.text('Albums'), findsOneWidget);
  });

  testBothViewports('survives a tall sidebar and a long content list', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      QuarkSplitView(
        sidebar: Column(
          mainAxisSize: MainAxisSize.min,
          children: [for (var i = 0; i < 40; i++) Text('album $i')],
        ),
        slivers: [
          SliverList.builder(
            itemCount: 500,
            itemBuilder: (context, index) => SizedBox(
              height: 48,
              child: Text('a very long row label $index' * 3),
            ),
          ),
        ],
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
  });

  testBothViewports('contentBuilder wraps the content and never the sidebar '
      '(#4494)', (tester, size) async {
    await pumpAt(
      tester,
      QuarkSplitView(
        isSidebarOpen: true,
        sidebar: const Text('Albums'),
        contentBuilder: (context, content) => Stack(
          key: const ValueKey('wrapper'),
          children: [
            content,
            const Positioned(
              top: 0,
              right: 0,
              child: SizedBox(key: ValueKey('overlay'), width: 20, height: 20),
            ),
          ],
        ),
        slivers: [
          SliverList.builder(
            itemCount: 30,
            itemBuilder: (context, index) =>
                SizedBox(height: 48, child: Text('row $index')),
          ),
        ],
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(find.text('row 0'), findsOne);
    final overlay = find.byKey(const ValueKey('overlay'));
    expect(
      find.ancestor(of: overlay, matching: find.byType(CustomScrollView)),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('wrapper')),
        matching: find.text('row 0'),
      ),
      findsOne,
    );
    // Beside the wide pane, not over it.
    final sidebar = tester.getRect(
      find.byKey(const ValueKey('split_view_sidebar')),
    );
    expect(tester.getTopRight(overlay).dx, size.width);
    if (size == wideViewport) {
      expect(
        find.ancestor(
          of: find.byKey(const ValueKey('split_view_sidebar')),
          matching: find.byKey(const ValueKey('wrapper')),
        ),
        findsNothing,
      );
      expect(tester.getTopLeft(overlay).dx, greaterThan(sidebar.right));
    }
  });

  testBothViewports('a hidden sidebar peeks over content that keeps its size '
      '(#5876)', (tester, size) async {
    final peek = find.byKey(const ValueKey('split_view_peek'));
    Future<Rect> pump({required bool peeking}) async {
      await pumpAt(
        tester,
        QuarkSplitView(
          isSidebarOpen: false,
          isSidebarCollapsed: true,
          isSidebarPeeking: peeking,
          sidebar: const Text('Albums'),
          slivers: const [SliverToBoxAdapter(child: Text('row'))],
        ),
        size: size,
      );
      await tester.pumpAndSettle();
      return tester.getRect(find.byType(CustomScrollView));
    }

    final before = await pump(peeking: false);
    expect(find.text('Albums'), findsNothing);
    expect(await pump(peeking: true), before);
    expect(find.text('Albums'), findsOne);
    expect(tester.getRect(peek).left, 0);
    expect(tester.getRect(peek).height, before.height);
    await pump(peeking: false);
    expect(find.text('Albums'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('wide aligns the sidebar boundary and contentWidthOf to a '
      'vertical hinge (#6047)', (tester) async {
    const size = Size(951, 669);
    const hinge = Rect.fromLTRB(467, 0, 484, 669);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    late double reportedContentWidth;
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            displayFeatures: const [
              DisplayFeature(
                bounds: hinge,
                type: DisplayFeatureType.hinge,
                state: DisplayFeatureState.postureFlat,
              ),
            ],
          ),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) {
              reportedContentWidth = QuarkSplitView.contentWidthOf(context);
              return buildSplitView();
            },
          ),
        ),
      ),
    );
    await tester.pump();

    final pane = tester.getRect(
      find.byKey(const ValueKey('split_view_sidebar')),
    );
    final row = tester.getRect(find.text('row 0'));
    expect(pane.right, lessThanOrEqualTo(hinge.left));
    expect(row.left, greaterThanOrEqualTo(hinge.right));
    expect(reportedContentWidth, size.width - hinge.right);
    expect(tester.takeException(), isNull);
  });
}
