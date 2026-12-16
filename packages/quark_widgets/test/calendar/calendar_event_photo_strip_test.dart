import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The photos taken during an event: at most eight thumbnails, nothing at
/// all without photos, and taps reported out.
List<PhotoItem> _photos(int n) => [
  for (var i = 0; i < n; i++) PhotoItem(id: 'p$i', name: 'IMG_$i.jpg'),
];

Widget _strip({
  required List<PhotoItem> photos,
  int? total,
  ValueChanged<PhotoItem>? onOpen,
  VoidCallback? onSeeAll,
}) => CalendarEventPhotoStrip(
  photos: photos,
  total: total,
  thumbnailBuilder: (context, photo) => ColoredBox(
    key: ValueKey('thumb_${photo.id}'),
    color: QuarkTokens.of(context).border,
  ),
  onOpen: onOpen ?? (_) {},
  onSeeAll: onSeeAll ?? () {},
);

void main() {
  testBothViewports('shows up to eight thumbnails and the total', (
    tester,
    size,
  ) async {
    await pumpAt(tester, _strip(photos: _photos(12), total: 12), size: size);
    expect(find.text('Photos from this event'), findsOneWidget);
    expect(find.text('See all 12'), findsOneWidget);
    expect(find.byKey(const ValueKey('calendar_event_photo_p0')), findsOne);
    // The row scrolls; the ninth photo is never built.
    expect(find.byKey(const ValueKey('calendar_event_photo_p8')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('draws nothing without photos', (tester, size) async {
    await pumpAt(tester, _strip(photos: const []), size: size);
    expect(find.byKey(const ValueKey('calendar_event_photos')), findsNothing);
    expect(find.text('Photos from this event'), findsNothing);
  });

  testWidgets('says See all without a count when every photo shows', (
    tester,
  ) async {
    await pumpAt(tester, _strip(photos: _photos(3)));
    expect(find.text('See all'), findsOneWidget);
  });

  testWidgets('reports the photo tapped and See all', (tester) async {
    PhotoItem? opened;
    var seeAll = 0;
    await pumpAt(
      tester,
      _strip(
        photos: _photos(2),
        onOpen: (p) => opened = p,
        onSeeAll: () => seeAll++,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('calendar_event_photo_p1')));
    expect(opened?.id, 'p1');
    await tester.tap(
      find.byKey(const ValueKey('calendar_event_photos_see_all')),
    );
    expect(seeAll, 1);
    expect(find.bySemanticsLabel('IMG_1.jpg'), findsOneWidget);
  });

  testWidgets('the event form shows the strip under the title', (tester) async {
    await pumpAt(
      tester,
      CalendarEventEditor(
        draft: CalendarEventDraft(
          title: 'Recital',
          start: DateTime(2025, 6, 14, 15),
          end: DateTime(2025, 6, 14, 17),
        ),
        isNew: false,
        onChanged: (_) {},
        onCancel: () {},
        photos: _strip(photos: _photos(2)),
      ),
    );
    expect(find.byKey(const ValueKey('calendar_event_photos')), findsOne);
  });
}
