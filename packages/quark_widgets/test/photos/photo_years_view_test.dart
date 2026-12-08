import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

PhotoItem photo(String id) => PhotoItem(id: id, name: '$id.jpg');

/// Three years, newest first. 2024's covers have not loaded.
final months = [
  PhotoTimelineMonth(year: 2025, month: 3, count: 1200, photos: [photo('a')]),
  PhotoTimelineMonth(year: 2025, month: 1, count: 4, photos: [photo('b')]),
  const PhotoTimelineMonth(year: 2024, month: 7, count: 1),
  const PhotoTimelineMonth(year: 2023, month: 5, count: 0),
  PhotoTimelineMonth(year: 2022, month: 2, count: 30, photos: [photo('c')]),
];

void main() {
  Widget view({
    List<PhotoTimelineMonth>? timeline,
    bool isLoading = false,
    String? error,
    List<int>? taps,
    List<(int, int)>? sectionTaps,
    List<int>? shown,
  }) => CustomScrollView(
    slivers: [
      PhotoYearsView(
        months: timeline ?? months,
        crossAxisCount: 3,
        isLoading: isLoading,
        error: error,
        emptyState: const Text('No photos yet'),
        thumbnailBuilder: (context, item) => ColoredBox(
          key: ValueKey('thumb_${item.id}'),
          color: const Color(0xFF7C8AA0),
        ),
        onYearTap: (year, startIndex) {
          taps?.add(year);
          sectionTaps?.add((year, startIndex));
        },
        onYearShown: shown?.add,
      ),
    ],
  );

  testBothViewports('draws one tile per year with its count and cover', (
    tester,
    size,
  ) async {
    await pumpAt(tester, view(), size: size);

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('photo_years_view')), findsOne);
    expect(find.byKey(const ValueKey('photo_year_2025')), findsOne);
    expect(find.byKey(const ValueKey('photo_year_2024')), findsOne);
    expect(find.byKey(const ValueKey('photo_year_2022')), findsOne);
    // A year with no photos gets no tile.
    expect(find.byKey(const ValueKey('photo_year_2023')), findsNothing);
    expect(find.text('1,204 photos'), findsOne);
    expect(find.text('1 photo'), findsOne);
    // A year's cover is the first photo any of its months has loaded.
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('photo_year_2025')),
        matching: find.byKey(const ValueKey('thumb_a')),
      ),
      findsOne,
    );
    expect(find.byKey(const ValueKey('thumb_b')), findsNothing);
    // The tiles are square, in three columns.
    final tile = tester.getSize(find.byKey(const ValueKey('photo_year_2025')));
    expect(tile.width, closeTo(tile.height, 0.01));
    expect(tile.width, lessThan(size.width / 3));
  });

  testBothViewports('survives large text', (tester, size) async {
    tester.platformDispatcher.textScaleFactorTestValue = largeTextScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpAt(tester, view(), size: size);

    expect(tester.takeException(), isNull);
  });

  testWidgets('reports the year tapped', (tester) async {
    final taps = <int>[];
    await pumpAt(tester, view(taps: taps));

    await tester.tap(find.byKey(const ValueKey('photo_year_2024')));
    await tester.tap(find.byKey(const ValueKey('photo_year_2022')));
    expect(taps, [2024, 2022]);
  });

  testWidgets('names each year to a screen reader', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpAt(tester, view());

    expect(find.bySemanticsLabel('2025, 1,204 photos'), findsOne);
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
    expect(find.byKey(const ValueKey('photo_years_view')), findsNothing);

    await pumpAt(tester, view(timeline: const []), size: size);
    expect(find.text('No photos yet'), findsOne);
    expect(tester.takeException(), isNull);
  });

  testWidgets('asks for each year it builds, after the frame (#4494)', (
    tester,
  ) async {
    final shown = <int>[];
    await pumpAt(tester, view(shown: shown));
    // 2023 holds no photos, so it has no tile to build.
    expect(shown.toSet(), {2025, 2024, 2022});
  });

  testWidgets(
    'disambiguates keys and reports section start when a year repeats (#4564)',
    (tester) async {
      final repeated = [
        PhotoTimelineMonth(
          year: 2025,
          month: 3,
          count: 10,
          photos: [photo('q0')],
        ),
        PhotoTimelineMonth(
          year: 2024,
          month: 7,
          count: 5,
          photos: [photo('q1')],
        ),
        PhotoTimelineMonth(
          year: 2025,
          month: 3,
          count: 4,
          photos: [photo('m0')],
        ),
      ];
      final taps = <(int, int)>[];
      await pumpAt(tester, view(timeline: repeated, sectionTaps: taps));

      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('photo_year_2025')), findsOne);
      expect(find.byKey(const ValueKey('photo_year_2024')), findsOne);
      expect(find.byKey(const ValueKey('photo_year_2025_1')), findsOne);

      await tester.tap(find.byKey(const ValueKey('photo_year_2025')));
      await tester.tap(find.byKey(const ValueKey('photo_year_2025_1')));
      expect(taps, [(2025, 0), (2025, 15)]);
    },
  );

  testWidgets('does not call onYearShown after unmount (#4564)', (
    tester,
  ) async {
    final shown = <int>[];
    final mountedNotifier = ValueNotifier<bool>(true);
    addTearDown(mountedNotifier.dispose);
    // Schedule an earlier post-frame callback that synchronously unmounts
    // PhotoYearsView before its own post-frame callback runs.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      mountedNotifier.value = false;
      tester.binding.buildOwner!.buildScope(tester.binding.rootElement!);
      tester.binding.buildOwner!.finalizeTree();
    });
    await pumpAt(
      tester,
      ValueListenableBuilder<bool>(
        valueListenable: mountedNotifier,
        builder: (context, show, _) {
          if (!show) return const SizedBox();
          return view(shown: shown);
        },
      ),
    );
    await tester.pump();
    expect(shown, isEmpty);
  });
}
