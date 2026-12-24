import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Plain-language playlist import result dialog: counts, missing songs, and actions.
void main() {
  testBothViewports('reports matched and unmatched counts and missing tracks', (
    tester,
    size,
  ) async {
    var opened = 0;
    var closed = 0;

    await pumpAt(
      tester,
      PlaylistIoResultDialog(
        summary: const PlaylistIoImportSummary(
          playlistName: 'Road Trip',
          totalCount: 16,
          matchedCount: 14,
          unmatchedCount: 2,
          matchedExact: 10,
          matchedRelocated: 3,
          matchedByTags: 1,
          missingEntries: [
            PlaylistIoMissingEntry(
              title: 'Blue in Green',
              artist: 'Bill Evans Trio',
              rawPath: 'D:\\Music\\Blue in Green.flac',
              reason: 'Not on this Quark',
            ),
            PlaylistIoMissingEntry(
              title: 'Jazz FM',
              rawPath: 'https://stream.example.com/jazz.mp3',
              reason: 'Remote stream URLs are not supported',
              remote: true,
            ),
          ],
        ),
        onOpenPlaylist: () => opened++,
        onClose: () => closed++,
      ),
      size: size,
    );

    expect(
      find.byKey(const ValueKey('playlist_io_result_dialog')),
      findsOneWidget,
    );
    expect(
      find.text('14 of 16 songs found; 2 are not on this Quark'),
      findsOneWidget,
    );
    expect(find.text('10 by path · 3 moved · 1 by song info'), findsOneWidget);
    expect(find.text('Bill Evans Trio — Blue in Green'), findsOneWidget);
    expect(find.text('Jazz FM'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('playlist_io_result_missing_0')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('playlist_io_result_missing_1')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('playlist_io_result_open')));
    await tester.pump();
    expect(opened, 1);

    await tester.tap(find.byKey(const ValueKey('playlist_io_result_close')));
    await tester.pump();
    expect(closed, 1);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('shows clean all-found summary when nothing is missing', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      PlaylistIoResultDialog(
        summary: const PlaylistIoImportSummary(
          playlistName: 'Favorites',
          totalCount: 8,
          matchedCount: 8,
          unmatchedCount: 0,
          matchedExact: 8,
        ),
        onClose: () {},
      ),
      size: size,
    );

    expect(find.text('All 8 songs found on this Quark'), findsOneWidget);
    expect(find.text('Not found on this Quark'), findsNothing);
    expect(find.byKey(const ValueKey('playlist_io_result_open')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
