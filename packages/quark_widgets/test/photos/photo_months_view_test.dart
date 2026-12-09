import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

PhotoItem photo(String id) => PhotoItem(id: id, name: '$id.jpg');

final march = PhotoTimelineMonth(
  year: 2025,
  month: 3,
  count: 2400,
  photos: [for (var i = 0; i < 3; i++) photo('m$i')],
);
final february = PhotoTimelineMonth(
  year: 2025,
  month: 2,
  count: 2,
  photos: [photo('f0'), photo('f1')],
);
const january = PhotoTimelineMonth(year: 2025, month: 1, count: 0);

void main() {
  Widget view({
    List<PhotoTimelineMonth>? timeline,
    bool isLoading = false,
    String? error,
    List<PhotoTimelineMonth>? taps,
  }) => CustomScrollView(
    slivers: [
      PhotoMonthsView(
        months: timeline ?? [march, february, january],
        crossAxisCount: 6,
        isLoading: isLoading,
        error: error,
        emptyState: const Text('No photos yet'),
        thumbnailBuilder: (context, item) => ColoredBox(
          key: ValueKey('thumb_${item.id}'),
          color: const Color(0xFF7C8AA0),
        ),
        onMonthTap: (month) => taps?.add(month),
      ),
    ],
  );

  testBothViewports('draws one row per month with its photos on hand', (
    tester,
    size,
  ) async {
    await pumpAt(tester, view(), size: size);

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('photo_months_view')), findsOne);
    final row = find.byKey(const ValueKey('photo_month_2025-03'));
    expect(row, findsOne);
    expect(find.byKey(const ValueKey('photo_month_2025-02')), findsOne);
    // A month with no photos gets no row.
    expect(find.byKey(const ValueKey('photo_month_2025-01')), findsNothing);
    expect(find.text('March 2025'), findsOne);
    expect(find.text('2,400 photos'), findsOne);
    // Every loaded photo shows, up to a row's worth.
    for (final id in ['m0', 'm1', 'm2', 'f0', 'f1']) {
      expect(find.byKey(ValueKey('thumb_$id')), findsOne);
    }
    // The tiles are square and fit six across the row.
    final tile = tester.getSize(find.byKey(const ValueKey('thumb_m0')));
    expect(tile.width, closeTo(tile.height, 0.01));
    expect(tile.width * 6, lessThanOrEqualTo(size.width));
    // The rows line up whatever they hold.
    expect(
      tester.getSize(find.byKey(const ValueKey('thumb_f0'))),
      tester.getSize(find.byKey(const ValueKey('thumb_m0'))),
    );
  });

  testBothViewports('survives large text', (tester, size) async {
    tester.platformDispatcher.textScaleFactorTestValue = largeTextScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpAt(tester, view(), size: size);

    expect(tester.takeException(), isNull);
  });

  testWidgets('reports the month tapped', (tester) async {
    final taps = <PhotoTimelineMonth>[];
    await pumpAt(tester, view(taps: taps));

    await tester.tap(find.byKey(const ValueKey('photo_month_2025-02')));
    expect(taps, [february]);
  });

  testWidgets('names each month to a screen reader', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpAt(tester, view());

    expect(find.bySemanticsLabel('March 2025, 2,400 photos'), findsOne);
    handle.dispose();
  });

  testBothViewports('shows loading, error and empty states', (
    tester,
    size,
  ) async {
    await pumpAt(tester, view(timeline: const [], isLoading: true), size: size);
    expect(find.byType(QuarkLoader), findsOne);

    await pumpAt(tester, view(error: 'Couldn’t load your photos.'), size: size);
    expect(find.text('Couldn’t load your photos.'), findsOne);

    await pumpAt(tester, view(timeline: const [january]), size: size);
    expect(find.text('No photos yet'), findsOne);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('jumps to a year whose rows were never built, and asks '
      'for each month it builds (#4494)', (tester, size) async {
    // Ten years of months, newest first, none of them loaded.
    final timeline = [
      for (var year = 2025; year > 2015; year--)
        for (var month = 12; month >= 1; month--)
          PhotoTimelineMonth(year: year, month: month, count: 30),
    ];
    final key = GlobalKey<PhotoMonthsViewState>();
    final shown = <String>[];
    await pumpAt(
      tester,
      CustomScrollView(
        slivers: [
          const SliverToBoxAdapter(child: SizedBox(height: 80)),
          PhotoMonthsView(
            key: key,
            months: timeline,
            crossAxisCount: 6,
            emptyState: const SizedBox(),
            thumbnailBuilder: (context, item) => const SizedBox(),
            onMonthTap: (_) {},
            onMonthShown: (month) => shown.add(month.id),
          ),
        ],
      ),
      size: size,
    );
    await tester.pump();
    expect(shown, contains('2025-12'));
    expect(shown, isNot(contains('2017-12')));
    expect(find.byKey(const ValueKey('photo_month_2017-12')), findsNothing);

    key.currentState!.jumpToMonth(year: 2017);
    await tester.pump();
    await tester.pump();
    expect(tester.takeException(), isNull);
    final row = find.byKey(const ValueKey('photo_month_2017-12'));
    expect(row, findsOne);
    expect(tester.getTopLeft(row).dy, closeTo(0, 0.5));
    expect(shown, contains('2017-12'));

    key.currentState!.jumpToMonth(year: 2017, month: 6);
    await tester.pump();
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('photo_month_2017-06'))).dy,
      closeTo(0, 0.5),
    );
  });

  testWidgets('disambiguates keys when a month repeats (#4564)', (
    tester,
  ) async {
    final repeated = [
      PhotoTimelineMonth(
        year: 2025,
        month: 3,
        count: 10,
        photos: [photo('q0')],
      ),
      PhotoTimelineMonth(
        year: 2024,
        month: 12,
        count: 5,
        photos: [photo('q1')],
      ),
      PhotoTimelineMonth(year: 2025, month: 3, count: 4, photos: [photo('m0')]),
    ];
    final taps = <PhotoTimelineMonth>[];
    await pumpAt(tester, view(timeline: repeated, taps: taps));

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('photo_month_2025-03')), findsOne);
    expect(find.byKey(const ValueKey('photo_month_2025-03_1')), findsOne);

    await tester.tap(find.byKey(const ValueKey('photo_month_2025-03_1')));
    expect(taps, [repeated[2]]);
  });

  testWidgets('jumpToMonth is a no-op while showing an error (#4564)', (
    tester,
  ) async {
    final key = GlobalKey<PhotoMonthsViewState>();
    await pumpAt(
      tester,
      CustomScrollView(
        slivers: [
          PhotoMonthsView(
            key: key,
            months: [march, february],
            crossAxisCount: 6,
            error: 'Could not load album.',
            emptyState: const SizedBox(),
            thumbnailBuilder: (context, item) => const SizedBox(),
            onMonthTap: (_) {},
          ),
        ],
      ),
    );
    expect(find.text('Could not load album.'), findsOne);
    key.currentState!.jumpToMonth(year: 2025, month: 2);
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('jumpToMonth with startIndex jumps to repeated section (#4564)', (
    tester,
  ) async {
    // Enough months that the repeated 2025-03 section starts off-screen.
    final timeline = [
      for (var m = 12; m >= 1; m--)
        PhotoTimelineMonth(year: 2025, month: m, count: 10),
      for (var m = 12; m >= 1; m--)
        PhotoTimelineMonth(year: 2024, month: m, count: 10),
      const PhotoTimelineMonth(year: 2025, month: 12, count: 5),
    ];
    final key = GlobalKey<PhotoMonthsViewState>();
    await pumpAt(
      tester,
      CustomScrollView(
        slivers: [
          PhotoMonthsView(
            key: key,
            months: timeline,
            crossAxisCount: 6,
            emptyState: const SizedBox(),
            thumbnailBuilder: (context, item) => const SizedBox(),
            onMonthTap: (_) {},
          ),
        ],
      ),
    );
    expect(find.byKey(const ValueKey('photo_month_2025-12_1')), findsNothing);

    // 24 months * 10 = 240; the repeated 2025-12 starts at photo index 240.
    key.currentState!.jumpToMonth(year: 2025, startIndex: 240);
    await tester.pump();
    expect(find.byKey(const ValueKey('photo_month_2025-12_1')), findsOne);
  });

  testWidgets('does not call onMonthShown after unmount (#4564)', (
    tester,
  ) async {
    final shown = <PhotoTimelineMonth>[];
    final show = ValueNotifier<bool>(true);
    addTearDown(show.dispose);
    // Schedule an earlier post-frame callback that synchronously unmounts
    // PhotoMonthsView before its own post-frame callback runs.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      show.value = false;
      tester.binding.buildOwner!.buildScope(tester.binding.rootElement!);
      tester.binding.buildOwner!.finalizeTree();
    });
    await pumpAt(
      tester,
      ValueListenableBuilder<bool>(
        valueListenable: show,
        builder: (context, visible, _) {
          if (!visible) return const SizedBox();
          return CustomScrollView(
            slivers: [
              PhotoMonthsView(
                months: [march, february],
                crossAxisCount: 6,
                emptyState: const SizedBox(),
                thumbnailBuilder: (context, item) => const SizedBox(),
                onMonthTap: (_) {},
                onMonthShown: shown.add,
              ),
            ],
          );
        },
      ),
    );
    await tester.pump();
    expect(shown, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
