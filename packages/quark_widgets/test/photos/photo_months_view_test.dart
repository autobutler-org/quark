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
}
