import 'package:flutter/foundation.dart';
import 'package:quark/controllers/play_queue_controller.dart';
import 'package:quark/models/music_history_entry.dart';
import 'package:quark/models/music_playlist.dart';
import 'package:quark/services/music_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/music_queue_shuffle.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Creates a user playlist on the Quark from [name] and [tracks].
typedef CreateMusicQueuePlaylistFn =
    Future<MusicPlaylist> Function(
      String name, {
      List<MusicPlaylistTrackRef>? tracks,
    });

/// Reads the signed-in user's recent play history for "Fewer repeats" shuffle.
typedef ListMusicPlayHistoryFn =
    Future<List<MusicHistoryEntry>> Function({
      MusicHistorySort sort,
      int? limit,
    });

/// Outcome of saving the active play queue as a playlist.
typedef MusicQueueSavePlaylistResult = ({
  bool saved,
  bool truncated,
  String? error,
});

/// Coordinates async queue-sheet actions over [queue] (#3000): saving the
/// current queue as a `.m3u8` playlist and loading local play-history recency
/// for [MusicQueueShuffleMode.fewerRepeats].
///
/// All network calls are injectable function parameters defaulting to
/// [MusicService], and every user-facing error message comes from [Errors].
class MusicQueueSheetController extends ChangeNotifier {
  /// Creates a sheet controller over [queue]. Tests pass fake
  /// [createPlaylist] and [listHistory] callbacks.
  MusicQueueSheetController({
    required this.queue,
    CreateMusicQueuePlaylistFn createPlaylist = MusicService.createPlaylist,
    ListMusicPlayHistoryFn listHistory = MusicService.listHistory,
  }) : _createPlaylist = createPlaylist,
       _listHistory = listHistory;

  /// How many recent play-history entries to fetch for Fewer repeats weighting.
  static const int historyFetchLimit = 200;

  /// The play queue this controller acts on.
  final PlayQueueController queue;
  final CreateMusicQueuePlaylistFn _createPlaylist;
  final ListMusicPlayHistoryFn _listHistory;

  bool _savingPlaylist = false;
  bool _loadingHistory = false;
  String? _error;
  bool _disposed = false;

  /// Whether a "Save as playlist" request is in flight.
  bool get isSavingPlaylist => _savingPlaylist;

  /// Whether play history is being fetched for "Fewer repeats".
  bool get isLoadingHistory => _loadingHistory;

  /// Latest user-facing error from a queue-sheet action, or null.
  String? get error => _error;

  /// Clears any displayed error banner.
  void clearError() {
    if (_error == null) return;
    _error = null;
    notifyListeners();
  }

  /// Switches [queue]'s shuffle mode to [mode]. When [mode] is
  /// [MusicQueueShuffleMode.fewerRepeats], fetches recent play history in the
  /// background and applies recency weights; if offline, shuffle still works
  /// cleanly without blocking playback.
  Future<void> setShuffleMode(MusicQueueShuffleMode mode) async {
    _error = null;
    queue.setShuffleMode(mode);
    if (mode != MusicQueueShuffleMode.fewerRepeats) {
      notifyListeners();
      return;
    }
    _loadingHistory = true;
    notifyListeners();
    try {
      final entries = await _listHistory(
        sort: MusicHistorySort.recent,
        limit: historyFetchLimit,
      );
      if (_disposed) return;
      final recency = <String, DateTime>{};
      for (final entry in entries) {
        final playedAt = entry.lastPlayedAt;
        if (playedAt == null) continue;
        recency[musicTrackHistoryKey(entry.track.serial, entry.track.relPath)] =
            playedAt;
      }
      queue.setPlayHistory(recency);
    } catch (e) {
      // Offline or transient history failure falls back to uniform shuffle so
      // turning on Fewer repeats never interrupts listening.
      debugPrint('[music_queue_sheet_controller.dart] history load failed: $e');
    } finally {
      if (!_disposed) {
        _loadingHistory = false;
        notifyListeners();
      }
    }
  }

  /// Saves `[current, ...queued, ...upcoming]` (capped at
  /// [PlayQueueController.maxSavedPlaylistTracks]) to a new playlist named
  /// [name] via [MusicService.createPlaylist].
  Future<MusicQueueSavePlaylistResult> saveAsPlaylist(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      _error = Errors.nameBlank;
      notifyListeners();
      return (saved: false, truncated: false, error: _error);
    }
    final snapshot = queue.snapshotForPlaylist();
    if (snapshot.tracks.isEmpty) {
      _error = Errors.musicQueueEmptyToSave;
      notifyListeners();
      return (saved: false, truncated: false, error: _error);
    }
    _savingPlaylist = true;
    _error = null;
    notifyListeners();
    try {
      await _createPlaylist(
        trimmed,
        tracks: [
          for (final t in snapshot.tracks)
            (serial: t.serial, relPath: t.relPath),
        ],
      );
      return (saved: true, truncated: snapshot.truncated, error: null);
    } catch (e) {
      final message = Errors.musicQueueSavePlaylist(e);
      if (!_disposed) _error = message;
      return (saved: false, truncated: false, error: message);
    } finally {
      if (!_disposed) {
        _savingPlaylist = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
