import 'dart:async';

import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_loader.dart';
import '../models/music_lyric_line.dart';
import '../theme/quark_tokens.dart';
import '../theme/reduce_motion.dart';
import 'music_lyrics_view/music_lyrics_resume_pill.dart';

/// A track's lyrics in a scrolling panel, following playback when they are
/// [synced].
///
/// When [synced], the line sung at [position] (the last whose time has come,
/// found by binary search) is drawn bold in the primary color and kept in the
/// middle of the panel as [position] moves on, and tapping a line calls
/// [onSeek] with its time. Dragging or scrolling the synced list pauses
/// auto-follow so the listener can read ahead or back without being pulled
/// away, showing a **Back to current line** pill that resumes following on tap
/// (tapping any line or leaving the scroll idle for [autoResumeDelay] resumes
/// it too). Lyrics that are not synced are plain text the user scrolls.
///
/// Following scrolls smoothly, and jumps instead under reduced motion
/// (`reduceMotionOf`). When [height] is null, the panel fills its parent's
/// bounded height and falls back to [defaultHeight] in an unbounded parent.
/// [isLoading] shows a loader, [error] shows that message (the caller writes
/// it), and no lines show a plain-language empty state.
///
/// A caller who may change the song's lyrics passes [onAdd], which puts an
/// **Add lyrics** button on the empty state, and [onEdit], which puts an edit
/// button in the corner of lyrics that are shown.
///
/// Key prefixes: `music_lyrics_view` on the scroll view,
/// `music_lyrics_line_<index>` on each line, `music_lyrics_resume_follow`
/// on the floating button shown while manual scrolling pauses auto-follow,
/// `music_lyrics_add` on the empty state's button, and `music_lyrics_edit`
/// on the edit button.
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
    this.onAdd,
    this.onEdit,
    this.height,
    super.key,
  });

  /// Fallback height when [height] is null and the parent offers unbounded
  /// vertical space.
  static const double defaultHeight = 320;

  /// How long after manual scrolling stops before synced auto-follow resumes
  /// on its own.
  static const Duration autoResumeDelay = Duration(seconds: 5);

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

  /// Called when the person taps **Add lyrics** on the empty state. Null
  /// leaves the empty state without a button.
  final VoidCallback? onAdd;

  /// Called when the person taps the edit button on lyrics that are shown.
  /// Null leaves the button out.
  final VoidCallback? onEdit;

  /// Optional fixed height. When null, fills the parent's bounded height (or
  /// [defaultHeight] in an unbounded parent).
  final double? height;

  @override
  State<MusicLyricsView> createState() => _MusicLyricsViewState();
}

class _MusicLyricsViewState extends State<MusicLyricsView> {
  final _scrollController = ScrollController();

  /// Marks the current line so it can be scrolled into view.
  final _currentKey = GlobalKey();

  /// The current line's index, -1 before the first line.
  int _current = -1;

  /// Whether the listener manually scrolled synced lyrics away from follow.
  bool _userScrolling = false;

  /// Whether a manual scroll gesture is actively in progress.
  bool _isDragging = false;

  Timer? _resumeTimer;

  /// The index of the line sung at [position], -1 before the first.
  int _lineAt(Duration position) {
    if (!widget.synced || widget.lines.isEmpty) return -1;
    var lo = 0;
    var hi = widget.lines.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (widget.lines[mid].time <= position) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo - 1;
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
    final linesChanged = oldWidget.lines != widget.lines;
    if (linesChanged || !widget.synced) {
      _resumeTimer?.cancel();
      _resumeTimer = null;
      _userScrolling = false;
      _isDragging = false;
    }
    final current = _lineAt(widget.position);
    if (current != _current || linesChanged) {
      _current = current;
      if (!_userScrolling) {
        _follow(animate: !linesChanged);
      }
    }
  }

  @override
  void dispose() {
    _resumeTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  bool _onUserScroll(UserScrollNotification notification) {
    if (!widget.synced || widget.lines.isEmpty) return false;
    if (notification.direction != ScrollDirection.idle) {
      _resumeTimer?.cancel();
      _resumeTimer = null;
      _isDragging = true;
      if (!_userScrolling) {
        setState(() => _userScrolling = true);
      }
    } else if (_userScrolling) {
      _isDragging = false;
      _resumeTimer?.cancel();
      _resumeTimer = Timer(MusicLyricsView.autoResumeDelay, _onAutoResume);
    }
    return false;
  }

  void _onAutoResume() {
    _resumeTimer = null;
    if (!mounted || !_userScrolling || _isDragging) return;
    setState(() => _userScrolling = false);
    _follow(animate: true);
  }

  void _resumeFollow() {
    _resumeTimer?.cancel();
    _resumeTimer = null;
    _isDragging = false;
    if (_userScrolling) {
      setState(() => _userScrolling = false);
    }
    _follow(animate: true);
  }

  void _onLineTap(Duration time) {
    final onSeek = widget.onSeek;
    if (onSeek == null) return;
    _resumeFollow();
    onSeek(time);
  }

  /// After the next layout, centers the current line, or scrolls calmly back
  /// to the top when playback is before the first timestamp.
  void _follow({required bool animate}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _userScrolling) return;
      final duration = animate && !reduceMotionOf(context)
          ? const Duration(milliseconds: 300)
          : Duration.zero;
      if (_current < 0) {
        if (!_scrollController.hasClients || _scrollController.offset <= 0) {
          return;
        }
        if (duration == Duration.zero) {
          _scrollController.jumpTo(0);
        } else {
          _scrollController.animateTo(
            0,
            duration: duration,
            curve: Curves.easeOut,
          );
        }
        return;
      }
      final target = _currentKey.currentContext;
      if (target == null) return;
      Scrollable.ensureVisible(
        target,
        alignment: 0.5,
        duration: duration,
        curve: Curves.easeOut,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = widget.error;
    final onSeek = widget.synced ? widget.onSeek : null;
    final onAdd = widget.onAdd;
    final onEdit = widget.onEdit;
    final fixedHeight = widget.height;
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewHeight =
            fixedHeight ??
            (constraints.hasBoundedHeight
                ? constraints.maxHeight
                : MusicLyricsView.defaultHeight);
        return SizedBox(
          height: viewHeight,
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
              ? EmptyStateWidget(
                  icon: QuarkIcons.lyrics,
                  headline: 'No lyrics for this song yet',
                  subtext: onAdd == null
                      ? 'No lyrics are saved with this song.'
                      : 'You can add lyrics yourself.',
                  action: onAdd == null
                      ? null
                      : FilledButton.tonal(
                          key: const ValueKey('music_lyrics_add'),
                          onPressed: onAdd,
                          child: const Text('Add lyrics'),
                        ),
                )
              : Stack(
                  children: [
                    NotificationListener<UserScrollNotification>(
                      onNotification: _onUserScroll,
                      child: SingleChildScrollView(
                        key: const ValueKey('music_lyrics_view'),
                        controller: _scrollController,
                        padding: EdgeInsets.symmetric(
                          horizontal: tokens.spacingLg,
                          // Synced lyrics leave room to center the first and
                          // last line.
                          vertical: widget.synced
                              ? viewHeight / 2
                              : tokens.spacingMd,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final (i, line) in widget.lines.indexed)
                              Semantics(
                                selected: i == _current,
                                label: onSeek == null
                                    ? null
                                    : 'Jump to ${_formatLyricTime(line.time)}, '
                                          '${line.text.isEmpty ? 'instrumental pause' : line.text}',
                                child: InkWell(
                                  mouseCursor: WidgetStateMouseCursor.clickable,
                                  key: i == _current ? _currentKey : null,
                                  borderRadius: BorderRadius.circular(
                                    tokens.radiusSm,
                                  ),
                                  onTap: onSeek == null
                                      ? null
                                      : () => _onLineTap(line.time),
                                  // A tappable line is a full tap target.
                                  child: ExcludeSemantics(
                                    excluding: onSeek != null,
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
                                            key: ValueKey(
                                              'music_lyrics_line_$i',
                                            ),
                                            semanticsLabel: line.text.isEmpty
                                                ? 'Instrumental pause'
                                                : null,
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
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    if (onEdit != null)
                      Positioned(
                        top: tokens.spacingXs,
                        right: tokens.spacingXs,
                        child: IconButton(
                          key: const ValueKey('music_lyrics_edit'),
                          icon: const Icon(QuarkIcons.edit_outlined),
                          tooltip: 'Edit lyrics',
                          color: tokens.mutedForeground,
                          onPressed: onEdit,
                        ),
                      ),
                    if (widget.synced && _userScrolling)
                      Positioned(
                        left: tokens.spacingMd,
                        right: tokens.spacingMd,
                        bottom: tokens.spacingMd,
                        child: Center(
                          child: MusicLyricsResumePill(
                            onPressed: _resumeFollow,
                          ),
                        ),
                      ),
                  ],
                ),
        );
      },
    );
  }
}

/// Formats [d] as `M:SS` or `H:MM:SS` for screen-reader labels.
String _formatLyricTime(Duration d) {
  final totalSeconds = d.inSeconds < 0 ? 0 : d.inSeconds;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:${minutes.toString().padLeft(2, '0')}:$seconds';
  }
  return '$minutes:$seconds';
}
