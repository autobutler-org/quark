import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/music_queue_sheet_controller.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/widgets/music/music_cover.dart';
import 'package:quark/widgets/music/music_track_list.dart';
import 'package:quark/widgets/music/playlist_name_dialog.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The audio player's queue sheet (#2983, #3000): shows session history
/// ("Played earlier"), the track playing now, hand-queued songs with drag
/// reordering and tap-to-jump, upcoming songs labeled by source ("Next from
/// <Source>"), play-order shuffle controls, Undo, and Save as playlist.
class PlayQueueSheet extends StatefulWidget {
  /// Shows [queue]. When [onTrackChanged] is set, it is called after a jump or
  /// undo so the player switches to the new current track (and leaves audio
  /// uninterrupted if the current track did not change). [controller] is for
  /// tests.
  const PlayQueueSheet({
    required this.queue,
    this.onTrackChanged,
    this.controller,
    super.key,
  });

  /// The queue to show and change.
  final PlayQueueController queue;

  /// Called when an edit may have changed [queue.current].
  final VoidCallback? onTrackChanged;

  /// Optional controller for async actions (Save as playlist, Fewer repeats
  /// history fetch); created over [queue] when null.
  final MusicQueueSheetController? controller;

  @override
  State<PlayQueueSheet> createState() => _PlayQueueSheetState();
}

class _PlayQueueSheetState extends State<PlayQueueSheet> {
  late final MusicQueueSheetController _controller =
      widget.controller ?? MusicQueueSheetController(queue: widget.queue);
  bool _showHistory = false;

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  void _undo() {
    if (!widget.queue.undo()) return;
    _controller.clearError();
    widget.onTrackChanged?.call();
  }

  void _showUndoSnackBar(String message) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 5),
          content: Text(message),
          action: widget.queue.canUndo
              ? SnackBarAction(label: 'Undo', onPressed: _undo)
              : null,
        ),
      );
  }

  void _removeQueued(int index) {
    final title = index >= 0 && index < widget.queue.queued.length
        ? widget.queue.queued[index].title
        : '';
    widget.queue.removeQueued(index);
    _showUndoSnackBar(
      title.isEmpty ? 'Removed song from queue' : 'Removed "$title" from queue',
    );
  }

  void _clearQueue() {
    widget.queue.clearQueue();
    _showUndoSnackBar('Cleared Next in queue');
  }

  void _jumpToQueued(int index) {
    if (widget.queue.jumpToQueued(index) == null) return;
    widget.onTrackChanged?.call();
  }

  void _jumpToUpcoming(int index) {
    if (widget.queue.jumpToUpcoming(index) == null) return;
    widget.onTrackChanged?.call();
  }

  void _jumpToHistory(int index) {
    if (widget.queue.jumpToHistory(index) == null) return;
    widget.onTrackChanged?.call();
  }

  void _promoteUpcoming(int index) {
    final up = widget.queue.upcoming();
    final title = index >= 0 && index < up.length ? up[index].title : '';
    widget.queue.promoteUpcomingToQueued(index);
    _showUndoSnackBar(
      title.isEmpty
          ? 'Moved song to Next in queue'
          : 'Moved "$title" to Next in queue',
    );
  }

  void _removeUpcoming(int index) {
    final up = widget.queue.upcoming();
    final title = index >= 0 && index < up.length ? up[index].title : '';
    widget.queue.removeUpcoming(index);
    _showUndoSnackBar(
      title.isEmpty ? 'Skipped song' : 'Skipped "$title" for now',
    );
  }

  Future<void> _saveAsPlaylist() async {
    final name = await showPlaylistNameDialog(
      context,
      title: 'Save queue as playlist',
      submitLabel: 'Save',
      initialName: widget.queue.source?.title ?? '',
    );
    if (name == null || !mounted) return;
    final result = await _controller.saveAsPlaylist(name);
    if (!mounted) return;
    if (result.saved) {
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            result.truncated
                ? 'Saved the first ${PlayQueueController.maxSavedPlaylistTracks} songs to "$name".'
                : 'Saved queue as "$name".',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.queue, _controller]),
    builder: (context, _) {
      final queue = widget.queue;
      final current = queue.current;
      return MusicQueueList(
        nowPlaying: current == null ? null : musicTrackItem(current),
        sourceTitle: queue.source?.title,
        history: queue.recentHistory.map(musicTrackItem).toList(),
        showHistory: _showHistory,
        queued: queue.queued.map(musicTrackItem).toList(),
        upcoming: queue.upcoming().map(musicTrackItem).toList(),
        shuffleMode: queue.shuffleMode,
        canUndo: queue.canUndo,
        savingPlaylist: _controller.isSavingPlaylist,
        error: _controller.error,
        coverBuilder: (context, track) =>
            MusicCover(path: track.path, serial: track.serial),
        onToggleHistory: () => setState(() => _showHistory = !_showHistory),
        onTapHistory: _jumpToHistory,
        onTapQueued: _jumpToQueued,
        onReorderQueued: queue.reorderQueued,
        onRemoveQueued: _removeQueued,
        onClearQueue: _clearQueue,
        onTapUpcoming: _jumpToUpcoming,
        onPromoteUpcoming: _promoteUpcoming,
        onRemoveUpcoming: _removeUpcoming,
        onShuffleModeChanged: (mode) =>
            unawaited(_controller.setShuffleMode(mode)),
        onReshuffle: queue.reshuffle,
        onUndo: _undo,
        onSaveAsPlaylist: current != null || queue.queued.isNotEmpty
            ? _saveAsPlaylist
            : null,
      );
    },
  );
}
