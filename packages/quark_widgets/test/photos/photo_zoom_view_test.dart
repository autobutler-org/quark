import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

PhotoItem photo(String id) => PhotoItem(id: id, name: '$id.jpg');

final photos = [for (var i = 0; i < 12; i++) photo('p$i')];
final months = [
  PhotoTimelineMonth(
    year: 2025,
    month: 3,
    count: 6,
    photos: photos.sublist(0, 6),
  ),
  PhotoTimelineMonth(year: 2024, month: 8, count: 6, photos: photos.sublist(6)),
];

Widget thumb(BuildContext context, PhotoItem item) =>
    const ColoredBox(color: Color(0xFF7C8AA0));

/// The library at [level], the way a page composes it: the years and months
/// views, and the grid under day headers.
Widget library(PhotoZoomLevel level) => CustomScrollView(
  slivers: [
    switch (level) {
      PhotoZoomLevel.years => PhotoYearsView(
        months: months,
        crossAxisCount: 3,
        emptyState: const SizedBox(),
        thumbnailBuilder: thumb,
        onYearTap: (_, _) {},
      ),
      PhotoZoomLevel.months => PhotoMonthsView(
        months: months,
        crossAxisCount: 6,
        emptyState: const SizedBox(),
        thumbnailBuilder: thumb,
        onMonthTap: (_) {},
      ),
      PhotoZoomLevel.days => PhotoGrid(
        photos: photos,
        sections: const [
          PhotoGridSection(
            id: 'd1',
            label: 'Saturday, March 8, 2025',
            count: 6,
          ),
          PhotoGridSection(id: 'd2', label: 'Friday, August 2, 2024', count: 6),
        ],
        crossAxisCount: 4,
        emptyState: const SizedBox(),
        thumbnailBuilder: thumb,
        onTap: (_) {},
        onLongPress: (_) {},
      ),
    },
  ],
);

/// A host that follows every level the view asks for, as a page would.
class ZoomHost extends StatefulWidget {
  const ZoomHost({required this.initial, required this.requests, super.key});

  final PhotoZoomLevel initial;
  final List<PhotoZoomLevel> requests;

  @override
  State<ZoomHost> createState() => ZoomHostState();
}

class ZoomHostState extends State<ZoomHost> {
  late PhotoZoomLevel level = widget.initial;

  /// Moves to [next] the way a tap or a toolbar toggle would.
  void show(PhotoZoomLevel next) => setState(() => level = next);

  @override
  Widget build(BuildContext context) => PhotoZoomView(
    level: level,
    onLevelChanged: (next) {
      widget.requests.add(next);
      setState(() => level = next);
    },
    child: library(level),
  );
}

void main() {
  final years = find.byKey(const ValueKey('photo_zoom_years'));
  final monthsLevel = find.byKey(const ValueKey('photo_zoom_months'));
  final days = find.byKey(const ValueKey('photo_zoom_days'));

  // Each finger needs a pointer no earlier finger in the test used.
  var pointer = 100;

  Future<void> pinch(WidgetTester tester, {required double to}) async {
    final center = tester.getCenter(find.byType(PhotoZoomView));
    const from = 100.0;
    final a = await tester.startGesture(
      center - const Offset(from, 0),
      pointer: ++pointer,
    );
    final b = await tester.startGesture(
      center + const Offset(from, 0),
      pointer: ++pointer,
    );
    await tester.pump();
    for (var step = 1; step <= 4; step++) {
      final spread = from + (to - from) * step / 4;
      await a.moveTo(center - Offset(spread, 0));
      await b.moveTo(center + Offset(spread, 0));
      await tester.pump();
    }
    await a.up();
    await b.up();
    await tester.pumpAndSettle();
  }

  Future<void> host(
    WidgetTester tester,
    PhotoZoomLevel initial,
    List<PhotoZoomLevel> requests, {
    Size size = wideViewport,
    bool reduceMotion = false,
  }) => pumpAt(
    tester,
    Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
        child: ZoomHost(initial: initial, requests: requests),
      ),
    ),
    size: size,
  );

  testBothViewports('pinching in goes days, months, years', (
    tester,
    size,
  ) async {
    final requests = <PhotoZoomLevel>[];
    await host(tester, PhotoZoomLevel.days, requests, size: size);
    expect(days, findsOne);
    expect(find.text('Saturday, March 8, 2025'), findsOne);

    await pinch(tester, to: 40);
    expect(monthsLevel, findsOne);
    expect(find.byKey(const ValueKey('photo_months_view')), findsOne);

    await pinch(tester, to: 40);
    expect(years, findsOne);
    expect(find.byKey(const ValueKey('photo_years_view')), findsOne);

    // Nothing is further out than years.
    await pinch(tester, to: 40);
    expect(requests, [PhotoZoomLevel.months, PhotoZoomLevel.years]);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('spreading the fingers zooms back in', (
    tester,
    size,
  ) async {
    final requests = <PhotoZoomLevel>[];
    await host(tester, PhotoZoomLevel.years, requests, size: size);

    await pinch(tester, to: 160);
    await pinch(tester, to: 160);
    await pinch(tester, to: 160);
    expect(requests, [PhotoZoomLevel.months, PhotoZoomLevel.days]);
    expect(days, findsOne);
  });

  testWidgets('a small pinch or a one-finger drag changes nothing', (
    tester,
  ) async {
    final requests = <PhotoZoomLevel>[];
    await host(tester, PhotoZoomLevel.months, requests);

    await pinch(tester, to: 90);
    await tester.drag(find.byType(PhotoZoomView), const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(requests, isEmpty);
  });

  testWidgets('a trackpad pinch zooms too', (tester) async {
    final requests = <PhotoZoomLevel>[];
    await host(tester, PhotoZoomLevel.days, requests);

    final pad = await tester.createGesture(kind: PointerDeviceKind.trackpad);
    final center = tester.getCenter(find.byType(PhotoZoomView));
    await pad.panZoomStart(center);
    await pad.panZoomUpdate(center, scale: 0.5);
    await pad.panZoomEnd();
    await tester.pumpAndSettle();
    expect(requests, [PhotoZoomLevel.months]);
  });

  testBothViewports('animates the change between levels', (tester, size) async {
    final requests = <PhotoZoomLevel>[];
    await host(tester, PhotoZoomLevel.days, requests, size: size);

    final state = tester.state<ZoomHostState>(find.byType(ZoomHost));
    state.show(PhotoZoomLevel.months);
    await tester.pump();
    await tester.pump(PhotoZoomView.transition ~/ 2);
    // Halfway through, both levels are on screen.
    expect(days, findsOne);
    expect(monthsLevel, findsOne);

    await tester.pumpAndSettle();
    expect(days, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('swaps levels at once under reduced motion', (
    tester,
    size,
  ) async {
    final requests = <PhotoZoomLevel>[];
    await host(
      tester,
      PhotoZoomLevel.days,
      requests,
      size: size,
      reduceMotion: true,
    );

    final state = tester.state<ZoomHostState>(find.byType(ZoomHost));
    state.show(PhotoZoomLevel.months);
    await tester.pump();
    await tester.pump();
    expect(days, findsNothing);
    expect(monthsLevel, findsOne);
    expect(tester.hasRunningAnimations, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('zoom levels step one at a time', (tester) async {
    expect(PhotoZoomLevel.days.zoomedOut, PhotoZoomLevel.months);
    expect(PhotoZoomLevel.months.zoomedOut, PhotoZoomLevel.years);
    expect(PhotoZoomLevel.years.zoomedOut, isNull);
    expect(PhotoZoomLevel.years.zoomedIn, PhotoZoomLevel.months);
    expect(PhotoZoomLevel.months.zoomedIn, PhotoZoomLevel.days);
    expect(PhotoZoomLevel.days.zoomedIn, isNull);
  });
}
