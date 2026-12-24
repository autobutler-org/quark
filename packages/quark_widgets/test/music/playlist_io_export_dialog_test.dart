import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Playlist export format picker dialog: format selection, actions, and error state.
void main() {
  testBothViewports(
    'renders format choices and reports selection and actions',
    (tester, size) async {
      final chosen = <String>[];
      var exported = 0;
      var canceled = 0;

      await pumpAt(
        tester,
        PlaylistIoExportDialog(
          playlistName: 'Road Trip',
          selectedFormat: 'm3u8',
          onFormatChanged: chosen.add,
          onExport: () => exported++,
          onCancel: () => canceled++,
        ),
        size: size,
      );

      expect(
        find.byKey(const ValueKey('playlist_io_export_dialog')),
        findsOneWidget,
      );
      expect(find.text('Export "Road Trip"'), findsOneWidget);
      expect(find.text('Standard playlist (.m3u8)'), findsOneWidget);
      expect(find.text('Classic playlist (.pls)'), findsOneWidget);
      expect(find.text('Detailed playlist (.xspf)'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('playlist_io_export_option_pls')),
      );
      await tester.pump();
      expect(chosen, ['pls']);

      await tester.tap(
        find.byKey(const ValueKey('playlist_io_export_confirm')),
      );
      await tester.pump();
      expect(exported, 1);

      await tester.tap(find.byKey(const ValueKey('playlist_io_export_cancel')));
      await tester.pump();
      expect(canceled, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports('renders error text and disables actions while exporting', (
    tester,
    size,
  ) async {
    var exported = 0;

    await pumpAt(
      tester,
      PlaylistIoExportDialog(
        playlistName: 'A very long playlist title ' * 6,
        selectedFormat: 'xspf',
        isExporting: true,
        error: "Couldn't export the playlist.",
        onFormatChanged: (_) {},
        onExport: () => exported++,
        onCancel: () {},
      ),
      size: size,
    );

    expect(find.text("Couldn't export the playlist."), findsOneWidget);
    expect(find.byType(QuarkLoader), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('playlist_io_export_confirm')));
    await tester.pump();
    expect(exported, 0);
    expect(tester.takeException(), isNull);
  });
}
