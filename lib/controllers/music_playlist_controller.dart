import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/models/music_playlist.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/models/playlist_io.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/music_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// Updates a playlist's name and/or ordered track list.
typedef UpdateMusicPlaylistFn =
    Future<MusicPlaylist> Function(
      String name, {
      String? newName,
      List<MusicPlaylistTrackRef>? tracks,
    });

/// Exports the playlist serialized in [format].
typedef ExportPlaylistFileFn =
    Future<Uint8List> Function(String name, {PlaylistExportFormat format});

/// State behind [MusicPlaylistPage] (`/music/playlists/:name`, #4371): loads
/// one user-owned `.m3u8` playlist, supports drag-to-reorder, track removal,
/// renaming, and deletion, and refreshes on `music_library_changed` and
/// `resync`.
class MusicPlaylistController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller for the playlist [name]. Service callbacks default
  /// to [MusicService], so tests pass fakes.
  MusicPlaylistController({
    required String name,
    Future<MusicPlaylist> Function(String name) getPlaylist =
        MusicService.getPlaylist,
    UpdateMusicPlaylistFn updatePlaylist = MusicService.updatePlaylist,
    Future<void> Function(String name) deletePlaylist =
        MusicService.deletePlaylist,
    ExportPlaylistFileFn exportPlaylist = MusicService.exportPlaylist,
    Stream<FileEvent>? events,
  }) : _name = name,
       _getPlaylist = getPlaylist,
       _updatePlaylist = updatePlaylist,
       _deletePlaylist = deletePlaylist,
       _exportPlaylist = exportPlaylist {
    _events = (events ?? EventsService.instance.events).listen((event) {
      if (event.kind == 'music_library_changed' || event.kind == 'resync') {
        refresh();
      }
    });
  }

  final Future<MusicPlaylist> Function(String name) _getPlaylist;
  final UpdateMusicPlaylistFn _updatePlaylist;
  final Future<void> Function(String name) _deletePlaylist;
  final ExportPlaylistFileFn _exportPlaylist;
  late final StreamSubscription<FileEvent> _events;

  String _name;
  MusicPlaylist? _playlist;
  Object? _error;
  bool _saving = false;

  /// Current playlist name.
  String get name => _name;

  /// Loaded playlist, or null before the first successful fetch.
  MusicPlaylist? get playlist => _playlist;

  /// Ordered tracks in the playlist, empty before load.
  List<MusicPlaylistTrack> get tracks => _playlist?.tracks ?? const [];

  /// Playable (non-missing) tracks in playlist order.
  List<MusicTrack> get playableTracks =>
      _playlist?.playableTracks ?? const <MusicTrack>[];

  /// Thrown object from the last failed refresh, null after a good one.
  Object? get error => _error;

  /// True while a reorder, remove, rename, or delete request is in flight.
  bool get isSaving => _saving;

  /// Reloads the playlist from the Quark.
  Future<void> refresh() async {
    try {
      _playlist = await _getPlaylist(_name);
      _error = null;
    } catch (e) {
      _error = e;
    }
    notifyListeners();
  }

  /// Moves the track at [oldIndex] to [newIndex] (using `onReorderItem`'s
  /// post-removal destination index) and persists the new order. Returns the
  /// thrown error on failure after rolling back, or null.
  Future<Object?> reorder(int oldIndex, int newIndex) async {
    final current = _playlist;
    if (current == null ||
        oldIndex < 0 ||
        oldIndex >= current.tracks.length ||
        newIndex < 0 ||
        newIndex >= current.tracks.length ||
        newIndex == oldIndex) {
      return null;
    }
    final nextTracks = List<MusicPlaylistTrack>.of(current.tracks);
    final moved = nextTracks.removeAt(oldIndex);
    nextTracks.insert(newIndex, moved);
    return _saveTracks(current, nextTracks);
  }

  /// Removes the track at [index] from the playlist and persists the change.
  /// Returns the thrown error on failure after rolling back, or null.
  Future<Object?> removeAt(int index) async {
    final current = _playlist;
    if (current == null || index < 0 || index >= current.tracks.length) {
      return null;
    }
    final nextTracks = List<MusicPlaylistTrack>.of(current.tracks)
      ..removeAt(index);
    return _saveTracks(current, nextTracks);
  }

  Future<Object?> _saveTracks(
    MusicPlaylist previous,
    List<MusicPlaylistTrack> nextTracks,
  ) async {
    _playlist = previous.withTracks(nextTracks);
    _saving = true;
    notifyListeners();
    try {
      _playlist = await _updatePlaylist(
        _name,
        tracks: [for (final t in nextTracks) t.toRef()],
      );
      return null;
    } catch (e) {
      _playlist = previous;
      return e;
    } finally {
      _saving = false;
      notifyListeners();
    }
  }

  /// Renames the playlist to [newName]. Returns the updated name on success or
  /// the thrown error on failure.
  Future<({String? name, Object? error})> rename(String newName) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty || trimmed == _name) {
      return (name: _name, error: null);
    }
    _saving = true;
    notifyListeners();
    try {
      final updated = await _updatePlaylist(_name, newName: trimmed);
      _name = updated.name;
      _playlist = updated;
      return (name: _name, error: null);
    } catch (e) {
      return (name: null, error: e);
    } finally {
      _saving = false;
      notifyListeners();
    }
  }

  /// Downloads the playlist serialized in [format].
  Future<Uint8List> export({
    PlaylistExportFormat format = PlaylistExportFormat.m3u8,
  }) => _exportPlaylist(_name, format: format);

  /// Deletes the playlist. Returns the thrown error on failure, or null.
  Future<Object?> delete() async {
    _saving = true;
    notifyListeners();
    try {
      await _deletePlaylist(_name);
      return null;
    } catch (e) {
      return e;
    } finally {
      _saving = false;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _events.cancel();
    super.dispose();
  }
}
