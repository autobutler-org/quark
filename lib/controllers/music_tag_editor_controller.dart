import 'package:flutter/foundation.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/models/music_track_tags.dart';
import 'package:quark/services/music_service.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Reads embedded tags directly from one audio file.
typedef ReadMusicTagsFn =
    Future<MusicTrackTags> Function({required String relPath, String? serial});

/// Lists every track belonging to [albumKey].
typedef ListAlbumTracksFn = Future<List<MusicTrack>> Function(String albumKey);

/// Writes a partial tag patch to one or more tracks or an entire album.
typedef UpdateMusicTagsFn =
    Future<List<MusicTrack>> Function({
      List<({String serial, String relPath})>? tracks,
      String? albumKey,
      required MusicTagPatch patch,
    });

/// Coordinates loading live embedded tags and saving partial [MusicTagPatch]
/// edits for either a single audio file or an entire album (#4370).
///
/// Service calls arrive as injectable function parameters defaulting to
/// [MusicService] so unit tests can pass fakes without a mocking library.
class MusicTagEditorController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller editing one audio file at [relPath] on [serial].
  MusicTagEditorController.forTrack({
    required String relPath,
    String serial = '',
    ReadMusicTagsFn readTags = MusicService.readTags,
    UpdateMusicTagsFn updateTags = MusicService.updateTags,
  }) : _relPath = relPath,
       _serial = serial,
       _albumKey = null,
       _readTags = readTags,
       _listAlbumTracks = MusicService.listAlbumTracks,
       _updateTags = updateTags;

  /// Creates a controller editing every editable track in [albumKey].
  MusicTagEditorController.forAlbum({
    required String albumKey,
    ReadMusicTagsFn readTags = MusicService.readTags,
    ListAlbumTracksFn listAlbumTracks = MusicService.listAlbumTracks,
    UpdateMusicTagsFn updateTags = MusicService.updateTags,
  }) : _relPath = null,
       _serial = '',
       _albumKey = albumKey,
       _readTags = readTags,
       _listAlbumTracks = listAlbumTracks,
       _updateTags = updateTags;

  final String? _relPath;
  final String _serial;
  final String? _albumKey;
  final ReadMusicTagsFn _readTags;
  final ListAlbumTracksFn _listAlbumTracks;
  final UpdateMusicTagsFn _updateTags;

  bool _loading = true;
  bool _submitting = false;
  Object? _loadError;
  Object? _saveError;
  MusicTagValues? _initial;
  int _trackCount = 0;
  bool _allAlbumTracksEditable = false;
  List<({String serial, String relPath})> _editableTargets = const [];
  String? _unsupportedReason;

  /// Whether the initial live tags are still being fetched.
  bool get loading => _loading;

  /// Whether a save request is currently in flight.
  bool get isSubmitting => _submitting;

  /// Error thrown while loading initial tags, or null on success.
  Object? get loadError => _loadError;

  /// Error thrown while saving tags, or null on success.
  Object? get saveError => _saveError;

  /// The merged initial tag values for the form, null until [load] succeeds.
  MusicTagValues? get initial => _initial;

  /// How many editable tracks the save will update.
  int get trackCount => _trackCount;

  /// Non-null when no target track has an editable audio format.
  String? get unsupportedReason => _unsupportedReason;

  /// Whether this edit targets an entire album rather than a single track.
  bool get isAlbumEdit => _albumKey != null;

  /// Loads the live embedded tags for the target track or album.
  Future<void> load() async {
    _loading = true;
    _loadError = null;
    _unsupportedReason = null;
    notifyListeners();
    try {
      final albumKey = _albumKey;
      if (albumKey != null) {
        final tracks = await _listAlbumTracks(albumKey);
        final editable = [
          for (final t in tracks)
            if (isEditableAudioTagFile(t.relPath)) t,
        ];
        if (editable.isEmpty) {
          _editableTargets = const [];
          _trackCount = 0;
          _unsupportedReason = tracks.isEmpty
              ? 'No tracks found for this album'
              : audioTagEditDisabledReason(tracks.first.relPath);
          _loading = false;
          notifyListeners();
          return;
        }
        final live = <MusicTagValues>[];
        // Read live tags in bounded batches to avoid overwhelming the server.
        const batchSize = 8;
        for (var i = 0; i < editable.length; i += batchSize) {
          final slice = editable.sublist(
            i,
            i + batchSize > editable.length ? editable.length : i + batchSize,
          );
          final loaded = await Future.wait([
            for (final t in slice)
              _readTags(relPath: t.relPath, serial: t.serial),
          ]);
          live.addAll(loaded.map((t) => t.toTagValues()));
        }
        _allAlbumTracksEditable = editable.length == tracks.length;
        _editableTargets = [
          for (final t in editable) (serial: t.serial, relPath: t.relPath),
        ];
        _trackCount = editable.length;
        _initial = MusicTagValues.merge(live);
      } else {
        final relPath = _relPath!;
        final tags = await _readTags(relPath: relPath, serial: _serial);
        if (!tags.editable) {
          _unsupportedReason = audioTagEditDisabledReason(relPath);
          _loading = false;
          notifyListeners();
          return;
        }
        _editableTargets = [(serial: _serial, relPath: relPath)];
        _trackCount = 1;
        _initial = tags.toTagValues();
      }
    } catch (e) {
      _loadError = e;
    }
    _loading = false;
    notifyListeners();
  }

  /// Saves [patch] to the target track(s). Returns true on success.
  Future<bool> save(MusicTagPatch patch) async {
    if (_submitting || patch.isEmpty) return false;
    _submitting = true;
    _saveError = null;
    notifyListeners();
    try {
      final albumKey = _albumKey;
      if (albumKey != null && _allAlbumTracksEditable) {
        await _updateTags(albumKey: albumKey, patch: patch);
      } else {
        await _updateTags(tracks: _editableTargets, patch: patch);
      }
      _submitting = false;
      notifyListeners();
      return true;
    } catch (e) {
      _saveError = e;
      _submitting = false;
      notifyListeners();
      return false;
    }
  }
}
