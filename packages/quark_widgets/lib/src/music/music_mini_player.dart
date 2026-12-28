import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';
import 'music_cover_art.dart';

/// The mini player bar: what is playing, in a strip at the bottom of every
/// page, with play/pause, next and close, and a tap anywhere else to open
/// the full player.
///
/// It draws what it is given and plays nothing: each press calls back, and
/// the caller decides what the player does. A null [onNext] disables next,
/// such as at the end of a queue that does not repeat; a null [onClose]
/// leaves the close button out. While [isLoading] the play button is a
/// [QuarkLoader], and an [error] takes the place of [subtitle]. A thin line
/// along its top, in the border color, shows [progress] in the primary. The cover comes from [coverBuilder],
/// since loading it needs the network.
///
/// Nothing animates but the loader, which follows reduced motion on its
/// own; the progress bar only moves as [progress] does. The bar keeps clear
/// of the bottom safe area itself.
///
/// Chat's voice messages use the same bar (#5838): [openLabel] and
/// [coverLabel] say what the bar opens and shows when that is no track, and
/// [onSpeed] adds a button that reads [speed].
///
/// Key prefixes: `music_mini_player` on the tap target that opens the full
/// player, and `music_mini_player_play`, `music_mini_player_next`,
/// `music_mini_player_speed` and `music_mini_player_close` on the buttons.
///
/// ```dart
/// MusicMiniPlayer(
///   title: track.title,
///   subtitle: track.artist,
///   isPlaying: player.isPlaying,
///   progress: player.progress,
///   onPlayPause: player.togglePlay,
///   onNext: queue.hasNext ? player.next : null,
///   onOpen: openFullPlayer,
///   onClose: player.close,
/// );
/// ```
class MusicMiniPlayer extends StatelessWidget {
  /// Creates the bar for the track called [title].
  const MusicMiniPlayer({
    required this.title,
    required this.isPlaying,
    required this.onPlayPause,
    required this.onOpen,
    this.subtitle = '',
    this.isLoading = false,
    this.error,
    this.progress = 0,
    this.coverBuilder,
    this.onNext,
    this.onClose,
    this.openLabel = 'Open player',
    this.coverLabel,
    this.speed = 1,
    this.onSpeed,
    super.key,
  });

  /// The track's title.
  final String title;

  /// The line under the title, such as the artist; empty for none.
  final String subtitle;

  /// Whether the track is playing, which makes the play button pause.
  final bool isPlaying;

  /// Whether the track is loading, which shows a loader for the play button.
  final bool isLoading;

  /// Why the track cannot play, shown in place of [subtitle]; null for none.
  final String? error;

  /// How far through the track playback is, from 0 to 1.
  final double progress;

  /// Builds the cover art. Null shows the placeholder disc.
  final WidgetBuilder? coverBuilder;

  /// Called to play or pause.
  final VoidCallback onPlayPause;

  /// Called to move on to the next track. Null disables the button.
  final VoidCallback? onNext;

  /// Called when the bar itself is tapped, to open the full player.
  final VoidCallback onOpen;

  /// Called to stop playback and put the bar away. Null leaves the button
  /// out.
  final VoidCallback? onClose;

  /// What a screen reader says a tap on the bar does.
  final String openLabel;

  /// What a screen reader calls the cover; null for "Cover for [title]".
  final String? coverLabel;

  /// How fast it plays, on the speed button.
  final double speed;

  /// Called to change the speed. Null leaves the button out.
  final VoidCallback? onSpeed;

  @override
  Widget build(BuildContext context) {
    final speedLabel =
        '${speed == speed.roundToDouble() ? speed.round() : speed}×';
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final error = this.error;
    final line = error ?? subtitle;
    final onClose = this.onClose;
    return Material(
      color: tokens.card,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LinearProgressIndicator(
            value: progress.clamp(0.0, 1.0),
            minHeight: 2,
            color: tokens.primary,
            backgroundColor: tokens.border,
          ),
          SafeArea(
            top: false,
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    button: true,
                    label: openLabel,
                    child: InkWell(
                      mouseCursor: WidgetStateMouseCursor.clickable,
                      key: const ValueKey('music_mini_player'),
                      onTap: onOpen,
                      child: Padding(
                        padding: EdgeInsets.all(tokens.spacingSm),
                        child: Row(
                          children: [
                            SizedBox.square(
                              dimension: 40,
                              child: MusicCoverArt(
                                coverBuilder: coverBuilder,
                                semanticLabel: coverLabel ?? 'Cover for $title',
                              ),
                            ),
                            SizedBox(width: tokens.spacingSm),
                            Expanded(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodyMedium,
                                  ),
                                  if (line.isNotEmpty)
                                    Semantics(
                                      liveRegion: error != null,
                                      child: Text(
                                        line,
                                        // An error is worth a second line on
                                        // a phone, where little fits on one.
                                        maxLines: error != null ? 2 : 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                              color: error != null
                                                  ? tokens.error
                                                  : tokens.mutedForeground,
                                            ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                if (isLoading)
                  const SizedBox.square(
                    dimension: 48,
                    child: Center(child: QuarkLoader(size: 20)),
                  )
                else
                  IconButton(
                    key: const ValueKey('music_mini_player_play'),
                    tooltip: isPlaying ? 'Pause' : 'Play',
                    icon: Icon(
                      isPlaying ? QuarkIcons.pause : QuarkIcons.play_arrow,
                    ),
                    onPressed: onPlayPause,
                  ),
                IconButton(
                  key: const ValueKey('music_mini_player_next'),
                  tooltip: 'Next',
                  icon: const Icon(QuarkIcons.skip_next),
                  onPressed: onNext,
                ),
                if (onSpeed != null)
                  Tooltip(
                    message: 'Playback speed',
                    child: TextButton(
                      key: const ValueKey('music_mini_player_speed'),
                      style: TextButton.styleFrom(
                        minimumSize: const Size.square(
                          kMinInteractiveDimension,
                        ),
                        padding: EdgeInsets.zero,
                      ),
                      onPressed: onSpeed,
                      child: Text(speedLabel),
                    ),
                  ),
                if (onClose != null)
                  IconButton(
                    key: const ValueKey('music_mini_player_close'),
                    tooltip: 'Stop',
                    icon: const Icon(QuarkIcons.close),
                    onPressed: onClose,
                  ),
                SizedBox(width: tokens.spacingXs),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
