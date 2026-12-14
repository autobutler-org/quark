import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_loader.dart';
import '../models/music_lyric_line.dart';
import '../theme/quark_tokens.dart';
import '../theme/reduce_motion.dart';

/// A track's lyrics in a scrolling panel [height] tall, following playback
/// when they are [synced].
///
/// When [synced], the line sung at [position] (the last whose time has come)
/// is drawn bold in the primary color and kept in the middle of the panel as
/// [position] moves on, and tapping a line calls [onSeek] with its time.
/// Lyrics that are not synced are plain text the user scrolls. Following
/// scrolls smoothly, and jumps instead under reduced motion
/// (`reduceMotionOf`). [isLoading] shows a loader, [error] shows that message
/// (the caller writes it), and no lines show a "No lyrics" state.
///
/// Key prefixes: `music_lyrics_view` on the scroll view,
/// `music_lyrics_line_<index>` on each line.
///
/// ```dart
/// MusicLyricsView(
///   lines: lyrics.lines,
///   synced: lyrics.synced,
///   position: player.value.position,
///   onSeek: player.seekTo,
/// );
/// ```
class MusicLyricsView extends StatefulWidget {
  /// Creates the panel for [lines] at playback [position].
  const MusicLyricsView({
    required this.lines,
    this.synced = false,
    this.position = Duration.zero,
    this.isLoading = false,
    this.error,
    this.onSeek,
    this.height = 320,
    super.key,
  });

  /// The lyrics, in time order when [synced].
  final List<MusicLyricLine> lines;

  /// Whether every line carries the time it is sung at.
  final bool synced;

  /// Where playback is; picks the current line when [synced].
  final Duration position;

  /// Whether the lyrics are still loading.
  final bool isLoading;

  /// A message saying the lyrics could not be loaded, or null.
  final String? error;

  /// Called with a synced line's time when it is tapped. Null leaves the
  /// lines without a tap action.
  final ValueChanged<Duration>? onSeek;

  /// The panel's height.
  final double height;

  @override
  State<MusicLyricsView> createState() => _MusicLyricsViewState();
}

class _MusicLyricsViewState extends State<MusicLyricsView> {
  /// Marks the current line so it can be scrolled into view.
  final _currentKey = GlobalKey();

  /// The current line's index, -1 before the first line.
  int _current = -1;

  /// The index of the line sung at [position], -1 before the first.
  int _lineAt(Duration position) {
    if (!widget.synced) return -1;
    var found = -1;
    for (var i = 0; i < widget.lines.length; i++) {
      if (widget.lines[i].time > position) break;
      found = i;
    }
    return found;
  }

  @override
  void initState() {
    super.initState();
    _current = _lineAt(widget.position);
    _follow(animate: false);
  }

  @override
  void didUpdateWidget(MusicLyricsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final current = _lineAt(widget.position);
    if (current != _current || oldWidget.lines != widget.lines) {
      _current = current;
      _follow(animate: oldWidget.lines == widget.lines);
    }
  }

  /// After the next layout, centers the current line.
  void _follow({required bool animate}) {
    if (_current < 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _currentKey.currentContext;
      if (!mounted || target == null) return;
      Scrollable.ensureVisible(
        target,
        alignment: 0.5,
        duration: animate && !reduceMotionOf(context)
            ? const Duration(milliseconds: 300)
            : Duration.zero,
        curve: Curves.easeOut,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = widget.error;
    final onSeek = widget.synced ? widget.onSeek : null;
    return SizedBox(
      height: widget.height,
      child: widget.isLoading
          ? const Center(child: QuarkLoader())
          : error != null
          ? Center(
              child: Padding(
                padding: EdgeInsets.all(tokens.spacingLg),
                child: Text(
                  error,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: tokens.mutedForeground),
                ),
              ),
            )
          : widget.lines.isEmpty
          ? const EmptyStateWidget(
              icon: QuarkIcons.lyrics,
              headline: 'No lyrics',
              subtext:
                  'Put a .lrc file with the same name beside the track, or '
                  'add lyrics to its tags.',
            )
          : SingleChildScrollView(
              key: const ValueKey('music_lyrics_view'),
              padding: EdgeInsets.symmetric(
                horizontal: tokens.spacingLg,
                // Synced lyrics leave room to center the first and last.
                vertical: widget.synced ? widget.height / 2 : tokens.spacingMd,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (i, line) in widget.lines.indexed)
                    InkWell(
                      key: i == _current ? _currentKey : null,
                      borderRadius: BorderRadius.circular(tokens.radiusSm),
                      onTap: onSeek == null ? null : () => onSeek(line.time),
                      // A tappable line is a full tap target.
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minHeight: kMinInteractiveDimension,
                        ),
                        child: Center(
                          child: Padding(
                            padding: EdgeInsets.symmetric(
                              vertical: tokens.spacingXs,
                            ),
                            child: Text(
                              line.text.isEmpty ? '♪' : line.text,
                              key: ValueKey('music_lyrics_line_$i'),
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 18,
                                height: 1.4,
                                fontWeight: i == _current
                                    ? FontWeight.w700
                                    : FontWeight.w400,
                                color: i == _current
                                    ? tokens.primary
                                    : widget.synced
                                    ? tokens.mutedForeground
                                    : tokens.foreground,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
    );
  }
}
