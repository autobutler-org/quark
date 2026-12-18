import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// An album grid card, including its cover slot and stable album-key callback.
void main() {
  Widget tile({String title = 'Kind of Blue', ValueChanged<String>? onTap}) =>
      SizedBox(
        width: 220,
        child: AlbumGridTile(
          albumKey: 'kind-of-blue',
          title: title,
          albumArtist: 'Miles Davis',
          year: 1959,
          trackCount: 5,
          coverBuilder: (context) => const Text('cover'),
          onTap: onTap ?? (_) {},
        ),
      );

  testBothViewports('renders album details and reports the album key', (
    tester,
    size,
  ) async {
    final selected = <String>[];
    await pumpAt(
      tester,
      Center(child: tile(onTap: selected.add)),
      size: size,
    );

    expect(find.text('Kind of Blue'), findsOneWidget);
    expect(find.text('Miles Davis · 1959'), findsOneWidget);
    expect(find.text('5 tracks'), findsOneWidget);
    expect(find.text('cover'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('music_album_kind-of-blue')));
    await tester.pump();

    expect(selected, ['kind-of-blue']);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('survives a long title and artist', (tester, size) async {
    await pumpAt(
      tester,
      Center(child: tile(title: 'A very long album title ' * 20)),
      size: size,
    );

    expect(tester.takeException(), isNull);
  });

  testBothViewports('offers add to playlist from card context menu', (
    tester,
    size,
  ) async {
    final added = <String>[];
    await pumpAt(
      tester,
      Center(
        child: SizedBox(
          width: 220,
          child: AlbumGridTile(
            albumKey: 'kind-of-blue',
            title: 'Kind of Blue',
            albumArtist: 'Miles Davis',
            year: 1959,
            trackCount: 5,
            onTap: (_) {},
            onAddToPlaylist: added.add,
          ),
        ),
      ),
      size: size,
    );

    await tester.tap(
      find.byKey(const ValueKey('music_album_menu_kind-of-blue')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('music_album_add_to_playlist_kind-of-blue')),
    );
    await tester.pumpAndSettle();

    expect(added, ['kind-of-blue']);
    expect(tester.takeException(), isNull);
  });

  for (final (brightness, tokens) in [
    (Brightness.dark, QuarkTokens.dark),
    (Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$brightness: card colors come from tokens', (tester) async {
      await pumpAt(tester, Center(child: tile()), brightness: brightness);

      final box = tester.widget<DecoratedBox>(
        find.byKey(const ValueKey('music_album_surface_kind-of-blue')),
      );
      final decoration = box.decoration as BoxDecoration;
      expect(decoration.color, tokens.card);
      expect(decoration.border, Border.all(color: tokens.border));
    });
  }

  testWidgets('opens Edit info context menu on long-press', (tester) async {
    final edited = <String>[];
    await pumpAt(
      tester,
      Center(
        child: SizedBox(
          width: 220,
          child: AlbumGridTile(
            albumKey: 'kind-of-blue',
            title: 'Kind of Blue',
            albumArtist: 'Miles Davis',
            year: 1959,
            trackCount: 5,
            onTap: (_) {},
            onEditInfo: edited.add,
          ),
        ),
      ),
    );

    await tester.longPress(
      find.byKey(const ValueKey('music_album_kind-of-blue')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('music_album_edit_info_kind-of-blue')),
    );
    await tester.pumpAndSettle();

    expect(edited, ['kind-of-blue']);
  });

  testWidgets('offers both Add to playlist and Edit info in one menu', (
    tester,
  ) async {
    final added = <String>[];
    final edited = <String>[];
    await pumpAt(
      tester,
      Center(
        child: SizedBox(
          width: 220,
          child: AlbumGridTile(
            albumKey: 'kind-of-blue',
            title: 'Kind of Blue',
            albumArtist: 'Miles Davis',
            year: 1959,
            trackCount: 5,
            onTap: (_) {},
            onAddToPlaylist: added.add,
            onEditInfo: edited.add,
          ),
        ),
      ),
    );

    final menu = find.byKey(const ValueKey('music_album_menu_kind-of-blue'));
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('music_album_add_to_playlist_kind-of-blue')),
    );
    await tester.pumpAndSettle();

    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('music_album_edit_info_kind-of-blue')),
    );
    await tester.pumpAndSettle();

    expect(added, ['kind-of-blue']);
    expect(edited, ['kind-of-blue']);
  });
}
