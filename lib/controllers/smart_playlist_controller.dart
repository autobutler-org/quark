import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/models/music_playlist.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/models/playlist_io.dart';
import 'package:quark/models/smart_playlist.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/music_service.dart';
import 'package:quark/utils/reload_pages.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// Fetches one evaluated page of a smart playlist.
typedef GetSmartPlaylistFn =
    Future<SmartPlaylistDetail> Function(
      String name, {
      int offset,
      int limit,
      int? seed,
    });

/// Updates a smart playlist's name and/or rules.
typedef UpdateSmartPlaylistFn =
    Future<SmartPlaylistDetail> Function(
      String name, {
      String? newName,
      SmartPlaylistSpec? spec,
    });

/// Previews unsaved smart playlist rules.
typedef PreviewSmartPlaylistFn =
    Future<SmartPlaylistPreview> Function(SmartPlaylistSpec spec, {int limit});

/// Materializes a smart playlist into a static `.m3u8` playlist.
typedef SnapshotSmartPlaylistFn =
    Future<MusicPlaylist> Function(
      String name, {
      required String targetName,
      int? seed,
    });

/// Exports a smart playlist as `.m3u8`, `.m3u`, `.pls`, `.xspf`, or `.nsp`.
typedef ExportSmartPlaylistFn =
    Future<Uint8List> Function(String name, {PlaylistExportFormat format});

/// State behind [SmartPlaylistPage] (`/music/smart-playlists/:name`, #3001):
/// evaluates a smart playlist lazily page by page on the server (avoiding eager
/// full-list loads on 100k-track libraries), preserves random sort seeds across
/// pages, and supports editing rules, snapshotting to a static playlist,
/// exporting, renaming, and deleting.
class SmartPlaylistController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller for the smart playlist [name]. Service callbacks
  /// default to [MusicService], so tests inject fakes directly.
  SmartPlaylistController({
    required String name,
    GetSmartPlaylistFn getSmartPlaylist = MusicService.getSmartPlaylist,
    UpdateSmartPlaylistFn updateSmartPlaylist =
        MusicService.updateSmartPlaylist,
    Future<void> Function(String name) deleteSmartPlaylist =
        MusicService.deleteSmartPlaylist,
    SnapshotSmartPlaylistFn snapshotSmartPlaylist =
        MusicService.snapshotSmartPlaylist,
    ExportSmartPlaylistFn exportPlaylist = MusicService.exportPlaylist,
    PreviewSmartPlaylistFn previewSmartPlaylist =
        MusicService.previewSmartPlaylist,
    Stream<FileEvent>? events,
    this.pageSize = defaultPageSize,
  }) : _name = name,
       _getSmartPlaylist = getSmartPlaylist,
       _updateSmartPlaylist = updateSmartPlaylist,
       _deleteSmartPlaylist = deleteSmartPlaylist,
       _snapshotSmartPlaylist = snapshotSmartPlaylist,
       _exportPlaylist = exportPlaylist,
       _previewSmartPlaylist = previewSmartPlaylist {
    _events = (events ?? EventsService.instance.events).listen((event) {
      if (event.kind == 'music_library_changed' || event.kind == 'resync') {
        refresh();
      }
    });
  }

  /// Default number of evaluated tracks fetched per page.
  static const int defaultPageSize = 100;

  /// Number of tracks requested per server page.
  final int pageSize;

  final GetSmartPlaylistFn _getSmartPlaylist;
  final UpdateSmartPlaylistFn _updateSmartPlaylist;
  final Future<void> Function(String name) _deleteSmartPlaylist;
  final SnapshotSmartPlaylistFn _snapshotSmartPlaylist;
  final ExportSmartPlaylistFn _exportPlaylist;
  final PreviewSmartPlaylistFn _previewSmartPlaylist;
  late final StreamSubscription<FileEvent> _events;

  String _name;
  SmartPlaylistDetail? _detail;
  final List<SmartPlaylistTrack> _tracks = [];
  int _seed = 0;
  Object? _error;
  bool _saving = false;
  bool _loadingMore = false;

  /// Current smart playlist name.
  String get name => _name;

  /// Loaded smart playlist metadata, or null before the first fetch.
  SmartPlaylistDetail? get detail => _detail;

  /// Plain-English summary of active rules.
  String get ruleSummary => _detail?.ruleSummary ?? '';

  /// Total matching tracks reported by the server (bounded by track limit).
  int get total => _detail?.total ?? 0;

  /// Loaded evaluated tracks across fetched pages.
  List<SmartPlaylistTrack> get tracks => List.unmodifiable(_tracks);

  /// Loaded playable tracks ready for `PlayQueueController`.
  List<MusicTrack> get playableTracks => [for (final t in _tracks) t.track];

  /// True when more evaluated pages are available on the server.
  bool get hasMore => _tracks.length < total;

  /// True while fetching the next page.
  bool get isLoadingMore => _loadingMore;

  /// True while updating, renaming, snapshotting, or deleting.
  bool get isSaving => _saving;

  /// Thrown object from the last failed refresh, or null.
  Object? get error => _error;

  /// Evaluates the smart playlist on the Quark again, as far as it was loaded.
  /// The seed of the first load is kept, so a random one stays in its order.
  Future<void> refresh() async {
    try {
      late SmartPlaylistDetail detail;
      var seed = _seed;
      final tracks = await reloadPages(
        loaded: _tracks.length,
        pageSize: pageSize,
        fetch: (offset, limit) async {
          detail = await _getSmartPlaylist(
            _name,
            offset: offset,
            limit: limit,
            seed: seed == 0 ? null : seed,
          );
          seed = detail.seed;
          return detail.tracks;
        },
      );
      _detail = detail;
      _seed = seed;
      _tracks
        ..clear()
        ..addAll(tracks);
      _error = null;
    } catch (e) {
      _error = e;
    }
    notifyListeners();
  }

  /// Fetches the next page of matching tracks, reusing the first page's random
  /// seed so paginated shuffled playlists never repeat tracks.
  Future<void> loadMore() async {
    if (_loadingMore || !hasMore) return;
    _loadingMore = true;
    notifyListeners();
    try {
      final page = await _getSmartPlaylist(
        _name,
        offset: _tracks.length,
        limit: pageSize,
        seed: _seed == 0 ? null : _seed,
      );
      _detail = page;
      _tracks.addAll(page.tracks);
    } catch (e) {
      _error = e;
    } finally {
      _loadingMore = false;
      notifyListeners();
    }
  }

  /// Previews unsaved rules for the editor dialog.
  Future<SmartPlaylistPreview> preview(SmartPlaylistSpec spec) =>
      _previewSmartPlaylist(spec, limit: 10);

  /// Updates the smart playlist's name and/or rules. Returns the resulting name
  /// on success or the thrown error on failure.
  Future<({String? name, Object? error})> update({
    String? newName,
    SmartPlaylistSpec? spec,
  }) async {
    _saving = true;
    notifyListeners();
    try {
      final trimmed = newName?.trim();
      final updated = await _updateSmartPlaylist(
        _name,
        newName: trimmed != null && trimmed.isNotEmpty && trimmed != _name
            ? trimmed
            : null,
        spec: spec,
      );
      _name = updated.name;
      _detail = updated;
      _seed = updated.seed;
      _tracks
        ..clear()
        ..addAll(updated.tracks);
      _error = null;
      return (name: _name, error: null);
    } catch (e) {
      return (name: null, error: e);
    } finally {
      _saving = false;
      notifyListeners();
    }
  }

  /// Freezes the current smart playlist matches into a new static `.m3u8`
  /// playlist named [targetName].
  Future<({MusicPlaylist? playlist, Object? error})> saveSnapshot(
    String targetName,
  ) async {
    _saving = true;
    notifyListeners();
    try {
      final playlist = await _snapshotSmartPlaylist(
        _name,
        targetName: targetName.trim(),
        seed: _seed == 0 ? null : _seed,
      );
      return (playlist: playlist, error: null);
    } catch (e) {
      return (playlist: null, error: e);
    } finally {
      _saving = false;
      notifyListeners();
    }
  }

  /// Downloads the smart playlist in [format] (frozen track list or `.nsp`
  /// rules).
  Future<Uint8List> export({
    PlaylistExportFormat format = PlaylistExportFormat.m3u8,
  }) => _exportPlaylist(_name, format: format);

  /// Deletes the `.nsp` smart playlist without deleting any audio files.
  Future<Object?> delete() async {
    _saving = true;
    notifyListeners();
    try {
      await _deleteSmartPlaylist(_name);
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
