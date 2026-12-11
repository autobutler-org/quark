import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  const counts = {
    PhotoMediaType.videos: 12,
    PhotoMediaType.screenshots: 311,
    PhotoMediaType.selfies: 0,
    PhotoMediaType.slowMotion: 3,
  };

  testBothViewports('lists only the kinds that hold something, in order', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      PhotoMediaTypeList(counts: counts, onSelected: (_) {}),
      size: size,
    );

    expect(find.text('Media types'), findsOneWidget);
    for (final id in ['videos', 'screenshots', 'slow-motion']) {
      expect(find.byKey(ValueKey('photo_media_type_$id')), findsOneWidget);
    }
    expect(
      find.byKey(const ValueKey('photo_media_type_selfies')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('photo_media_type_raw')), findsNothing);
    expect(find.text('311'), findsOneWidget);
    final videos = tester.getTopLeft(find.text('Videos')).dy;
    final shots = tester.getTopLeft(find.text('Screenshots')).dy;
    final slow = tester.getTopLeft(find.text('Slow motion')).dy;
    expect(videos < shots && shots < slow, isTrue);
    expect(
      find.byKey(const ValueKey('photo_media_type_pending')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testBothViewports('draws nothing when every kind is empty', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      PhotoMediaTypeList(
        counts: const {PhotoMediaType.videos: 0},
        isPending: true,
        onSelected: (_) {},
      ),
      size: size,
    );

    expect(find.text('Media types'), findsNothing);
    expect(
      find.byKey(const ValueKey('photo_media_type_pending')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testBothViewports('says the kinds are still being sorted', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      PhotoMediaTypeList(counts: counts, isPending: true, onSelected: (_) {}),
      size: size,
    );

    expect(find.text('Still sorting some photos'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a tap hands back its kind', (tester) async {
    final picked = <PhotoMediaType>[];
    await pumpAt(
      tester,
      PhotoMediaTypeList(
        counts: counts,
        selected: PhotoMediaType.videos,
        onSelected: picked.add,
      ),
    );

    await tester.tap(
      find.byKey(const ValueKey('photo_media_type_slow-motion')),
    );
    await tester.tap(find.byKey(const ValueKey('photo_media_type_videos')));

    expect(picked, [PhotoMediaType.slowMotion, PhotoMediaType.videos]);
  });

  test('byId reads the Quark\'s kind names', () {
    for (final type in PhotoMediaType.values) {
      expect(PhotoMediaType.byId(type.id), type);
    }
    expect(PhotoMediaType.byId('stickers'), isNull);
  });
}
