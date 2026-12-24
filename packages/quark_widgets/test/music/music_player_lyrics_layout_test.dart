import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Responsive audio player + lyrics layout: centered controls when lyrics are
/// hidden, full-height lyrics sheet with compact anchored controls on narrow
/// viewports, and side-by-side split on wide viewports.
void main() {
  Widget layout({required bool showLyrics}) => MusicPlayerLyricsLayout(
    showLyrics: showLyrics,
    controls: const Text('Full controls'),
    lyrics: const MusicLyricsView(
      lines: [MusicLyricLine(time: Duration.zero, text: 'Chorus line')],
      synced: true,
    ),
    compactControls: const MusicCompactPlaybackBar(
      position: Duration(seconds: 10),
      duration: Duration(minutes: 3),
      isPlaying: true,
    ),
  );

  testBothViewports('shows only controls when lyrics are hidden', (
    tester,
    size,
  ) async {
    await pumpAt(tester, layout(showLyrics: false), size: size);

    expect(find.text('Full controls'), findsOneWidget);
    expect(find.text('Chorus line'), findsNothing);
    expect(
      find.byKey(const ValueKey('music_player_lyrics_sheet')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('music_player_lyrics_split')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testBothViewports('switches between phone sheet and wide split view', (
    tester,
    size,
  ) async {
    await pumpAt(tester, layout(showLyrics: true), size: size);
    await tester.pumpAndSettle();

    expect(find.text('Chorus line'), findsOneWidget);
    if (size.width >= MusicPlayerLyricsLayout.wideBreakpoint) {
      expect(
        find.byKey(const ValueKey('music_player_lyrics_split')),
        findsOneWidget,
      );
      expect(find.text('Full controls'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('music_compact_playback_bar')),
        findsNothing,
      );
    } else {
      expect(
        find.byKey(const ValueKey('music_player_lyrics_sheet')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('music_compact_playback_bar')),
        findsOneWidget,
      );
      expect(find.text('Full controls'), findsNothing);
    }
    expect(tester.takeException(), isNull);
  });
}
