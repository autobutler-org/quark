import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _withCover = AlbumItem(id: 7, name: 'Trips', coverId: 'dev:a.jpg');
const _withoutCover = AlbumItem(id: 8, name: 'Empty');

/// #4194: an album shows the cover its account chose, and its glyph until
/// it has one.
void main() {
  Future<void> pumpCover(
    WidgetTester tester, {
    required AlbumItem album,
    Size size = wideViewport,
    bool withBuilder = true,
  }) => pumpAt(
    tester,
    Align(
      alignment: Alignment.topLeft,
      child: AlbumCover(
        album: album,
        size: 40,
        coverBuilder: withBuilder
            ? (context, album) => ColoredBox(
                key: ValueKey('picture_${album.coverId}'),
                color: Colors.teal,
              )
            : null,
        fallback: const Icon(QuarkIcons.photo_album_outlined, size: 16),
      ),
    ),
    size: size,
  );

  testBothViewports('draws the cover in a square of its size', (
    tester,
    size,
  ) async {
    await pumpCover(tester, album: _withCover, size: size);

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('picture_dev:a.jpg')), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const ValueKey('album_cover_7'))),
      const Size(40, 40),
    );
    expect(find.byIcon(QuarkIcons.photo_album_outlined), findsNothing);
  });

  testWidgets('shows the glyph for an album with no cover', (tester) async {
    await pumpCover(tester, album: _withoutCover);

    expect(find.byKey(const ValueKey('album_cover_8')), findsNothing);
    expect(find.byIcon(QuarkIcons.photo_album_outlined), findsOneWidget);
  });

  testWidgets('shows the glyph without a cover builder', (tester) async {
    await pumpCover(tester, album: _withCover, withBuilder: false);

    expect(find.byKey(const ValueKey('album_cover_7')), findsNothing);
    expect(find.byIcon(QuarkIcons.photo_album_outlined), findsOneWidget);
  });
}
