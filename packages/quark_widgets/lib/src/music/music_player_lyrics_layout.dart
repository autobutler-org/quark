import 'package:material_ui/material_ui.dart';

import '../theme/quark_tokens.dart';

/// Responsive layout for the audio player and its lyrics view.
///
/// When [showLyrics] is false, centers [controls] inside a scroll view so it
/// fits any height. When [showLyrics] is true, avoids nested scrolling:
/// - At widths `>=` [wideBreakpoint] (tablets and desktops), shows [controls]
///   on the left and full-height [lyrics] on the right in a side-by-side split.
/// - Below [wideBreakpoint] (phones), gives [lyrics] the full height above an
///   anchored [compactControls] bar at the bottom.
///
/// Nothing animates; layout switches cleanly at [wideBreakpoint].
///
/// Key prefixes: `music_player_lyrics_split` on the wide side-by-side layout
/// and `music_player_lyrics_sheet` on the narrow full-height lyrics layout.
///
/// ```dart
/// MusicPlayerLyricsLayout(
///   showLyrics: showLyrics,
///   controls: playerControls,
///   lyrics: lyricsPanel,
///   compactControls: compactBar,
/// );
/// ```
class MusicPlayerLyricsLayout extends StatelessWidget {
  /// Creates the responsive audio player and lyrics layout.
  const MusicPlayerLyricsLayout({
    required this.showLyrics,
    required this.controls,
    required this.lyrics,
    required this.compactControls,
    super.key,
  });

  /// Width at or above which player controls and lyrics appear side by side.
  static const double wideBreakpoint = 840;

  /// Whether the lyrics view is currently open.
  final bool showLyrics;

  /// Full player controls shown centered when lyrics are hidden, or on the
  /// left pane on wide screens.
  final Widget controls;

  /// Full-height lyrics panel shown on the right on wide screens or filling
  /// the space above [compactControls] on narrow screens.
  final Widget lyrics;

  /// Compact anchored transport bar shown beneath [lyrics] on narrow screens.
  final Widget compactControls;

  @override
  Widget build(BuildContext context) {
    if (!showLyrics) {
      return Center(child: SingleChildScrollView(child: controls));
    }
    final tokens = QuarkTokens.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= wideBreakpoint) {
          return Row(
            key: const ValueKey('music_player_lyrics_split'),
            children: [
              Expanded(
                child: Center(child: SingleChildScrollView(child: controls)),
              ),
              VerticalDivider(width: 1, thickness: 1, color: tokens.border),
              Expanded(child: lyrics),
            ],
          );
        }
        return Column(
          key: const ValueKey('music_player_lyrics_sheet'),
          children: [
            Expanded(child: lyrics),
            Divider(height: 1, thickness: 1, color: tokens.border),
            SafeArea(top: false, child: compactControls),
          ],
        );
      },
    );
  }
}
