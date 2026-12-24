import 'package:material_ui/material_ui.dart';

import '../models/music_queue_shuffle_mode.dart';
import '../theme/quark_tokens.dart';
import 'music_queue_list/music_queue_heading.dart';
import 'music_queue_list/music_queue_history_section.dart';
import 'music_queue_list/music_queue_row.dart';
import 'music_queue_list/music_queue_toolbar.dart';
import 'music_track_item.dart';

/// What a music player plays next (#2983, #3000): an optional collapsible
/// "Played earlier" history section, the track playing now, the tracks queued
/// by hand ("Play next", "Add to queue"), and the rest of the album, playlist,
/// artist, or library playback started from ("Next from `sourceTitle`").
///
/// It lists what it is given and changes nothing on its own; every action
/// reports out through callbacks so the parent controller owns queue state.
/// When [onReorderQueued] is set, "Next in queue" rows include drag handles
/// inside a [ReorderableListView]. Expanding "Played earlier" honors reduced
/// motion through [reduceMotionOf]. With nothing queued and nothing upcoming
/// it says so. It scrolls itself and sizes to its content, so it fits a bottom
/// sheet.
///
/// Key prefixes: `music_queue_now_playing` on the playing row,
/// `music_queue_history_toggle` and `music_queue_history_<index>` on the
/// played-earlier section, `music_queue_queued_<index>`,
/// `music_queue_drag_<index>`, and `music_queue_remove_<index>` on each queued
/// row, `music_queue_clear` on the clear button,
/// `music_queue_upcoming_<index>`, `music_queue_promote_<index>`, and
/// `music_queue_remove_upcoming_<index>` on each upcoming row,
/// `music_queue_shuffle_mode_<mode>` on each play-order choice,
/// `music_queue_reshuffle`, `music_queue_undo`, `music_queue_save_playlist`,
/// and `music_queue_error`. Each row also carries [TrackListTile]'s
/// `music_track_<path>`.
///
/// ```dart
/// MusicQueueList(
///   nowPlaying: current,
///   sourceTitle: 'Kind of Blue',
///   history: recentTracks,
///   showHistory: showHistory,
///   onToggleHistory: toggleHistory,
///   queued: queuedTracks,
///   upcoming: upcomingTracks,
///   shuffleMode: MusicQueueShuffleMode.trueShuffle,
///   canUndo: queue.canUndo,
///   onUndo: queue.undo,
///   onRemoveQueued: queue.removeQueued,
///   onReorderQueued: queue.reorderQueued,
///   onClearQueue: queue.clearQueue,
/// );
/// ```
class MusicQueueList extends StatelessWidget {
  /// Lists optional [history], [nowPlaying], [queued], and [upcoming].
  const MusicQueueList({
    this.nowPlaying,
    this.queued = const [],
    this.upcoming = const [],
    this.history = const [],
    this.showHistory = false,
    this.sourceTitle,
    this.shuffleMode,
    this.canUndo = false,
    this.savingPlaylist = false,
    this.error,
    this.coverBuilder,
    this.onToggleHistory,
    this.onTapHistory,
    this.onTapQueued,
    this.onReorderQueued,
    this.onRemoveQueued,
    this.onClearQueue,
    this.onTapUpcoming,
    this.onPromoteUpcoming,
    this.onRemoveUpcoming,
    this.onShuffleModeChanged,
    this.onReshuffle,
    this.onUndo,
    this.onSaveAsPlaylist,
    super.key,
  });

  /// The track playing, or null when nothing is.
  final MusicTrackItem? nowPlaying;

  /// The tracks queued by hand, in the order they will play.
  final List<MusicTrackItem> queued;

  /// The tracks after [queued], from the list playback started from.
  final List<MusicTrackItem> upcoming;

  /// Tracks already played in this session, most recent first.
  final List<MusicTrackItem> history;

  /// Whether the "Played earlier" section is expanded.
  final bool showHistory;

  /// Plain-language name of the source list (e.g. "Kind of Blue"). When
  /// non-empty, the upcoming heading reads `"Next from <sourceTitle>"`;
  /// otherwise it reads "Next up".
  final String? sourceTitle;

  /// Current shuffle mode shown in the play-order selector. Null hides the
  /// selector.
  final MusicQueueShuffleMode? shuffleMode;

  /// Whether an undoable queue edit is available.
  final bool canUndo;

  /// Whether saving the queue as a playlist is in progress.
  final bool savingPlaylist;

  /// Inline error message produced by the app's `Errors` helper, or null.
  final String? error;

  /// Builds a track's cover art. Null shows the placeholder.
  final Widget Function(BuildContext context, MusicTrackItem track)?
  coverBuilder;

  /// Called to expand or collapse the "Played earlier" section.
  final VoidCallback? onToggleHistory;

  /// Called with the index in [history] when a played-earlier row is tapped.
  final ValueChanged<int>? onTapHistory;

  /// Called with the index in [queued] when a queued row is tapped to jump.
  final ValueChanged<int>? onTapQueued;

  /// Called with `(oldIndex, newIndex)` (post-removal destination index) when
  /// a queued row is dragged to a new spot.
  final void Function(int oldIndex, int newIndex)? onReorderQueued;

  /// Called with the index in [queued] of the track to take out. Null hides
  /// the remove buttons.
  final ValueChanged<int>? onRemoveQueued;

  /// Called to empty [queued]. Null hides the clear button.
  final VoidCallback? onClearQueue;

  /// Called with the index in [upcoming] when an upcoming row is tapped.
  final ValueChanged<int>? onTapUpcoming;

  /// Called with the index in [upcoming] to move it into "Next in queue".
  final ValueChanged<int>? onPromoteUpcoming;

  /// Called with the index in [upcoming] to skip/remove it from upcoming.
  final ValueChanged<int>? onRemoveUpcoming;

  /// Called when the listener picks a new shuffle mode.
  final ValueChanged<MusicQueueShuffleMode>? onShuffleModeChanged;

  /// Called to mix the shuffled songs in a fresh order.
  final VoidCallback? onReshuffle;

  /// Called to undo the most recent queue edit.
  final VoidCallback? onUndo;

  /// Called to save the current queue as a playlist.
  final VoidCallback? onSaveAsPlaylist;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final coverBuilder = this.coverBuilder;
    final nowPlaying = this.nowPlaying;
    final onTapQueued = this.onTapQueued;
    final onReorderQueued = this.onReorderQueued;
    final onRemoveQueued = this.onRemoveQueued;
    final onClearQueue = this.onClearQueue;
    final onTapUpcoming = this.onTapUpcoming;
    final onPromoteUpcoming = this.onPromoteUpcoming;
    final onRemoveUpcoming = this.onRemoveUpcoming;
    final trimmedSource = sourceTitle?.trim() ?? '';
    final upcomingHeading = trimmedSource.isEmpty
        ? 'Next up'
        : 'Next from $trimmedSource';

    return ListView(
      shrinkWrap: true,
      padding: EdgeInsets.only(bottom: tokens.spacingMd),
      children: [
        MusicQueueToolbar(
          shuffleMode: shuffleMode,
          onShuffleModeChanged: onShuffleModeChanged,
          onReshuffle: onReshuffle,
          canUndo: canUndo,
          onUndo: onUndo,
          onSaveAsPlaylist: onSaveAsPlaylist,
          savingPlaylist: savingPlaylist,
          error: error,
        ),
        if (history.isNotEmpty)
          MusicQueueHistorySection(
            tracks: history,
            expanded: showHistory,
            onToggle: onToggleHistory,
            onTapTrack: onTapHistory,
            coverBuilder: coverBuilder,
          ),
        if (nowPlaying != null) ...[
          const MusicQueueHeading(text: 'Now playing'),
          MusicQueueRow(
            key: const ValueKey('music_queue_now_playing'),
            track: nowPlaying,
            coverBuilder: coverBuilder,
          ),
        ],
        if (queued.isNotEmpty) ...[
          MusicQueueHeading(
            text: 'Next in queue',
            action: onClearQueue == null
                ? null
                : TextButton(
                    key: const ValueKey('music_queue_clear'),
                    onPressed: onClearQueue,
                    child: const Text('Clear queue'),
                  ),
          ),
          if (onReorderQueued != null)
            ReorderableListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              itemCount: queued.length,
              onReorderItem: onReorderQueued,
              itemBuilder: (context, i) => MusicQueueRow(
                key: ValueKey('music_queue_queued_$i'),
                track: queued[i],
                coverBuilder: coverBuilder,
                onTap: onTapQueued == null ? null : () => onTapQueued(i),
                dragIndex: i,
                dragKey: ValueKey('music_queue_drag_$i'),
                onRemove: onRemoveQueued == null
                    ? null
                    : () => onRemoveQueued(i),
                removeKey: ValueKey('music_queue_remove_$i'),
              ),
            )
          else
            for (var i = 0; i < queued.length; i++)
              MusicQueueRow(
                key: ValueKey('music_queue_queued_$i'),
                track: queued[i],
                coverBuilder: coverBuilder,
                onTap: onTapQueued == null ? null : () => onTapQueued(i),
                onRemove: onRemoveQueued == null
                    ? null
                    : () => onRemoveQueued(i),
                removeKey: ValueKey('music_queue_remove_$i'),
              ),
        ],
        if (upcoming.isNotEmpty) ...[
          MusicQueueHeading(text: upcomingHeading),
          for (var i = 0; i < upcoming.length; i++)
            MusicQueueRow(
              key: ValueKey('music_queue_upcoming_$i'),
              track: upcoming[i],
              coverBuilder: coverBuilder,
              onTap: onTapUpcoming == null ? null : () => onTapUpcoming(i),
              onPromote: onPromoteUpcoming == null
                  ? null
                  : () => onPromoteUpcoming(i),
              promoteKey: ValueKey('music_queue_promote_$i'),
              onRemove: onRemoveUpcoming == null
                  ? null
                  : () => onRemoveUpcoming(i),
              removeKey: ValueKey('music_queue_remove_upcoming_$i'),
              removeTooltip: 'Skip song',
            ),
        ],
        if (queued.isEmpty && upcoming.isEmpty)
          Padding(
            padding: EdgeInsets.all(tokens.spacingMd),
            child: Text(
              'Nothing else to play.',
              textAlign: TextAlign.center,
              style: TextStyle(color: tokens.mutedForeground),
            ),
          ),
      ],
    );
  }
}
