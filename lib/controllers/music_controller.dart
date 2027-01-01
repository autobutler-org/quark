import 'dart:async';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:quark/models/classical_music.dart';
import 'package:quark/models/music_album.dart';
import 'package:quark/models/music_artist.dart';
import 'package:quark/models/music_genre.dart';
import 'package:quark/models/music_history_entry.dart';
import 'package:quark/models/music_playlist.dart';
import 'package:quark/models/music_status.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/models/playlist_io.dart';
import 'package:quark/models/smart_playlist.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/dropped_file_reader.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/music_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/services/upload_chunk_source.dart';
import 'package:quark/services/upload_manager.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/folder_picker.dart';
import 'package:quark/utils/music_config.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark/utils/upload_destination.dart';
import 'package:quark/utils/upload_tree_utils.dart';
import 'package:quark_widgets/quark_widgets.dart' show UploadTarget;

/// Lists tracks, keeping those of [albumKey], album [artist] or [genre].
typedef ListMusicTracksFn =
    Future<List<MusicTrack>> Function({
      String? albumKey,
      String? artist,
      String? genre,
    });

/// Lists albums, keeping album [artist]'s.
typedef ListMusicAlbumsFn = Future<List<MusicAlbum>> Function({String? artist});

/// Lists play history entries ordered by [sort].
typedef ListMusicHistoryFn =
    Future<List<MusicHistoryEntry>> Function({
      MusicHistorySort sort,
      int? limit,
    });

/// Creates a user playlist with optional initial [tracks].
typedef CreateMusicPlaylistFn =
    Future<MusicPlaylist> Function(
      String name, {
      List<MusicPlaylistTrackRef>? tracks,
    });

/// Updates a playlist's name and/or ordered tracks.
typedef UpdateMusicPlaylistEntryFn =
    Future<MusicPlaylist> Function(
      String name, {
      String? newName,
      List<MusicPlaylistTrackRef>? tracks,
    });

/// Exports a playlist serialized in [format].
typedef ExportMusicPlaylistFn =
    Future<Uint8List> Function(String name, {PlaylistExportFormat format});

/// Imports an M3U/M3U8/PLS/XSPF playlist file.
typedef ImportMusicPlaylistFn =
    Future<PlaylistImportResult> Function(
      Uint8List bytes, {
      String? name,
      String? filename,
      String? format,
      bool keepMissing,
    });

/// Lists grouped classical works, optionally filtered to one [composer].
typedef ListMusicWorksFn = Future<List<MusicWork>> Function({String? composer});

/// Creates a `.nsp` smart playlist with [name] and [spec].
typedef CreateSmartPlaylistFn =
    Future<SmartPlaylistDetail> Function(String name, SmartPlaylistSpec spec);

/// Fetches one evaluated page of a smart playlist.
typedef GetMusicSmartPlaylistFn =
    Future<SmartPlaylistDetail> Function(
      String name, {
      int offset,
      int limit,
      int? seed,
    });

/// Updates a smart playlist's name and/or rules.
typedef UpdateMusicSmartPlaylistFn =
    Future<SmartPlaylistDetail> Function(
      String name, {
      String? newName,
      SmartPlaylistSpec? spec,
    });

/// Previews unsaved smart playlist rules.
typedef PreviewMusicSmartPlaylistFn =
    Future<SmartPlaylistPreview> Function(SmartPlaylistSpec spec, {int limit});

/// Opens the device's file picker on the audio formats the music library
/// indexes; empty when the person closed it.
typedef PickMusicFn = Future<List<PendingUpload>> Function();

/// Makes the folder [folderName] in [folderPath] on the drive [serial], null
/// for built-in storage. A folder already there is left as it is.
typedef CreateMusicFolderFn =
    Future<void> Function(
      String folderPath,
      String folderName, {
      String? serial,
    });

/// Fetches the drives the Quark manages, to choose where uploaded music goes.
typedef ListMusicUploadDrivesFn = Future<List<StorageDevice>> Function();

/// Hands [uploads] to the app's upload queue, bound for [uploadPath] on the
/// drive [serial], null for built-in storage.
typedef EnqueueMusicUploadsFn =
    void Function({
      required List<PendingUpload> uploads,
      required String uploadPath,
      String? serial,
      String? note,
    });

/// Asks the person which drive, of [targets], the music goes to, starting on
/// [initial], with [notice] above the list when set. Null when they closed
/// the sheet.
typedef ChooseMusicDriveFn =
    Future<UploadTarget?> Function(
      List<UploadTarget> targets,
      UploadTarget initial,
      String? notice,
    );

/// What [MusicController.uploadMusic] did: how many songs it sent, and how
/// many files it turned away for not being supported audio.
typedef UploadMusicOutcome = ({int uploaded, int refused});

Future<List<PendingUpload>> _pickMusicFiles() =>
    pickFileUploads(extensions: MusicConfig.extensions);

/// State behind the Music pages (#3283): the library's songs, albums,
/// artists and genres, its scan status, a genre filter on the songs, and
/// search.
///
/// One controller serves all three pages. With neither [albumKey] nor
/// [artist] it is the whole library; with [albumKey] it lists that album's
/// tracks; with [artist] that album artist's albums and tracks. It fetches
/// again on `music_library_changed` and `resync`.
///
/// A failed refresh keeps what it had and sets [error]; a failed search sets
/// [searchError]. Both are the thrown objects, for the page to word with `Errors.message`.
/// Service calls arrive as parameters defaulting to [MusicService], so a
/// test passes fakes.
class MusicController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller. [events] defaults to the app's event stream;
  /// [searchDelay] is how long typing pauses before a search goes out.
  MusicController({
    this.albumKey,
    this.artist,
    ListMusicTracksFn listTracks = MusicService.listTracks,
    ListMusicAlbumsFn listAlbums = MusicService.listAlbums,
    Future<List<MusicArtist>> Function() listArtists = MusicService.listArtists,
    Future<List<MusicGenre>> Function() listGenres = MusicService.listGenres,
    Future<List<MusicComposer>> Function() listComposers =
        MusicService.listComposers,
    ListMusicWorksFn listWorks = MusicService.listWorks,
    Future<List<MusicSearchHit>> Function(String query) search =
        MusicService.search,
    Future<MusicStatus> Function() status = MusicService.status,
    Future<void> Function() rescan = MusicService.rescan,
    ListMusicHistoryFn listHistory = MusicService.listHistory,
    Future<List<MusicPlaylistSummary>> Function() listPlaylists =
        MusicService.listPlaylists,
    CreateMusicPlaylistFn createPlaylist = MusicService.createPlaylist,
    UpdateMusicPlaylistEntryFn updatePlaylist = MusicService.updatePlaylist,
    Future<void> Function(String name) deletePlaylist =
        MusicService.deletePlaylist,
    ExportMusicPlaylistFn exportPlaylist = MusicService.exportPlaylist,
    ImportMusicPlaylistFn importPlaylist = MusicService.importPlaylist,
    CreateSmartPlaylistFn createSmartPlaylist =
        MusicService.createSmartPlaylist,
    GetMusicSmartPlaylistFn getSmartPlaylist = MusicService.getSmartPlaylist,
    UpdateMusicSmartPlaylistFn updateSmartPlaylist =
        MusicService.updateSmartPlaylist,
    Future<void> Function(String name) deleteSmartPlaylist =
        MusicService.deleteSmartPlaylist,
    PreviewMusicSmartPlaylistFn previewSmartPlaylist =
        MusicService.previewSmartPlaylist,
    this.pickMusic = _pickMusicFiles,
    this.createFolder = FilesService.createFolder,
    this.listUploadDrives = listDevicesFresh,
    EnqueueMusicUploadsFn? enqueueUploads,
    Stream<UploadBatchResult>? uploadResults,
    bool Function()? isAdmin,
    String? Function()? currentUsername,
    Stream<FileEvent>? events,
    this.searchDelay = const Duration(milliseconds: 300),
  }) : _listTracks = listTracks,
       _listAlbums = listAlbums,
       _listArtists = listArtists,
       _listGenres = listGenres,
       _listComposers = listComposers,
       _listWorks = listWorks,
       _search = search,
       _status = status,
       _rescan = rescan,
       _listHistory = listHistory,
       _listPlaylists = listPlaylists,
       _createPlaylist = createPlaylist,
       _updatePlaylist = updatePlaylist,
       _deletePlaylist = deletePlaylist,
       _exportPlaylist = exportPlaylist,
       _importPlaylist = importPlaylist,
       _createSmartPlaylist = createSmartPlaylist,
       _getSmartPlaylist = getSmartPlaylist,
       _updateSmartPlaylist = updateSmartPlaylist,
       _deleteSmartPlaylist = deleteSmartPlaylist,
       _previewSmartPlaylist = previewSmartPlaylist,
       enqueueUploads = enqueueUploads ?? UploadManager.instance.enqueue,
       _uploadResults = uploadResults ?? UploadManager.instance.results,
       _isAdmin = isAdmin ?? (() => AppSettings.instance.isAdmin.value),
       _currentUsername =
           currentUsername ?? (() => AppSettings.instance.username) {
    _events = (events ?? EventsService.instance.events).listen((event) {
      if (event.kind == 'music_library_changed' || event.kind == 'resync') {
        refresh();
      }
    });
  }

  /// The album this controller lists, or null.
  final String? albumKey;

  /// The album artist this controller lists, or null.
  final String? artist;

  /// How long [search] waits for typing to pause.
  final Duration searchDelay;

  /// Maximum entries shown in each history strip on the Music page.
  static const int historyLimit = 20;

  /// Opens the file picker for Upload music.
  final PickMusicFn pickMusic;

  /// Makes the Music folder.
  final CreateMusicFolderFn createFolder;

  /// The drives music can be uploaded to, as they are now.
  final ListMusicUploadDrivesFn listUploadDrives;

  /// Sends the songs, through the queue Files uses.
  final EnqueueMusicUploadsFn enqueueUploads;

  final ListMusicTracksFn _listTracks;
  final ListMusicAlbumsFn _listAlbums;
  final Future<List<MusicArtist>> Function() _listArtists;
  final Future<List<MusicGenre>> Function() _listGenres;
  final Future<List<MusicComposer>> Function() _listComposers;
  final ListMusicWorksFn _listWorks;
  final Future<List<MusicSearchHit>> Function(String query) _search;
  final Future<MusicStatus> Function() _status;
  final Future<void> Function() _rescan;
  final ListMusicHistoryFn _listHistory;
  final Future<List<MusicPlaylistSummary>> Function() _listPlaylists;
  final CreateMusicPlaylistFn _createPlaylist;
  final UpdateMusicPlaylistEntryFn _updatePlaylist;
  final Future<void> Function(String name) _deletePlaylist;
  final ExportMusicPlaylistFn _exportPlaylist;
  final ImportMusicPlaylistFn _importPlaylist;
  final CreateSmartPlaylistFn _createSmartPlaylist;
  final GetMusicSmartPlaylistFn _getSmartPlaylist;
  final UpdateMusicSmartPlaylistFn _updateSmartPlaylist;
  final Future<void> Function(String name) _deleteSmartPlaylist;
  final PreviewMusicSmartPlaylistFn _previewSmartPlaylist;
  final Stream<UploadBatchResult> _uploadResults;
  final bool Function() _isAdmin;
  final String? Function() _currentUsername;
  late final StreamSubscription<FileEvent> _events;
  StreamSubscription<UploadBatchResult>? _resultsSub;
  final _uploadReports = StreamController<String>.broadcast();
  bool _uploading = false;
  Timer? _searchTimer;

  List<MusicTrack> _tracks = const [];
  List<MusicAlbum> _albums = const [];
  List<MusicArtist> _artists = const [];
  List<MusicGenre> _genres = const [];
  List<MusicComposer> _composers = const [];
  List<MusicWork> _works = const [];
  List<MusicPlaylistSummary> _playlists = const [];
  List<MusicHistoryEntry> _recentlyPlayed = const [];
  List<MusicHistoryEntry> _mostPlayed = const [];
  MusicStatus? _statusValue;
  Object? _error;
  String? _genre;
  String _query = '';
  List<MusicSearchHit> _results = const [];
  bool _searching = false;
  Object? _searchError;

  /// The tracks from the last good listing, in album order.
  List<MusicTrack> get tracks => _tracks;

  /// The albums from the last good listing, without blank-titled ones.
  /// Empty for an album.
  List<MusicAlbum> get albums => _albums;

  /// The album artists, without blank-named ones. Listed only for the whole
  /// library.
  List<MusicArtist> get artists => _artists;

  /// The genres, without blank-named ones. Listed only for the whole
  /// library.
  List<MusicGenre> get genres => _genres;

  /// Credited classical composers. Populated only when the readable library
  /// carries classical tags (`hasClassical`).
  List<MusicComposer> get composers => _composers;

  /// Grouped classical works. Populated only when the readable library
  /// carries classical tags (`hasClassical`).
  List<MusicWork> get works => _works;

  /// Whether the library has classical tags to show the Composers and Works
  /// tabs (#2995).
  bool get hasClassical =>
      (_statusValue?.hasClassical ?? false) ||
      _composers.isNotEmpty ||
      _works.isNotEmpty;

  /// The signed-in user's `.m3u8` playlists. Listed only for the whole
  /// library.
  List<MusicPlaylistSummary> get playlists => _playlists;

  /// The user's most recently played tracks. Listed only for the whole library.
  List<MusicHistoryEntry> get recentlyPlayed => _recentlyPlayed;

  /// The user's most played tracks. Listed only for the whole library.
  List<MusicHistoryEntry> get mostPlayed => _mostPlayed;

  /// The library's status, null before the first good listing and for an
  /// album or artist.
  MusicStatus? get status => _statusValue;

  /// The thrown object from the last failed refresh, null after a good one.
  Object? get error => _error;

  /// The genre [tracks] is filtered to, or null for every genre.
  String? get genre => _genre;

  /// The search text; empty when not searching.
  String get query => _query;

  /// The hits for [query], best first.
  List<MusicSearchHit> get results => _results;

  /// Whether a search for [query] is on its way.
  bool get isSearching => _searching;

  /// The thrown object from the last failed search, null after a good one.
  Object? get searchError => _searchError;

  bool get _isLibrary => albumKey == null && artist == null;

  /// Fetches everything this controller lists again.
  Future<void> refresh() async {
    Future<List<MusicHistoryEntry>?>? recentFuture;
    Future<List<MusicHistoryEntry>?>? mostFuture;
    Future<List<MusicPlaylistSummary>?>? playlistsFuture;
    if (_isLibrary) {
      recentFuture = _listHistory(
        sort: MusicHistorySort.recent,
        limit: historyLimit,
      ).then<List<MusicHistoryEntry>?>((v) => v, onError: (_) => null);
      mostFuture = _listHistory(
        sort: MusicHistorySort.most,
        limit: historyLimit,
      ).then<List<MusicHistoryEntry>?>((v) => v, onError: (_) => null);
      playlistsFuture = _listPlaylists().then<List<MusicPlaylistSummary>?>(
        (v) => v,
        onError: (_) => null,
      );
    }
    try {
      final results = await Future.wait<Object?>([
        _listTracks(albumKey: albumKey, artist: artist, genre: _genre),
        albumKey == null ? _listAlbums(artist: artist) : Future.value(null),
        _isLibrary ? _listArtists() : Future.value(null),
        _isLibrary ? _listGenres() : Future.value(null),
        _isLibrary ? _status() : Future.value(null),
      ]);
      _tracks = results[0]! as List<MusicTrack>;
      // Untagged files group under a blank album, artist and genre; a
      // blank row has nothing to show or link to, so it is dropped here.
      // Their tracks still list under Songs.
      _albums = [
        for (final a in results[1] as List<MusicAlbum>? ?? const <MusicAlbum>[])
          if (a.title.trim().isNotEmpty) a,
      ];
      _artists = [
        for (final a
            in results[2] as List<MusicArtist>? ?? const <MusicArtist>[])
          if (a.name.trim().isNotEmpty) a,
      ];
      _genres = [
        for (final g in results[3] as List<MusicGenre>? ?? const <MusicGenre>[])
          if (g.name.trim().isNotEmpty) g,
      ];
      _statusValue = results[4] as MusicStatus?;
      _error = null;
      if (_isLibrary && (_statusValue?.hasClassical ?? false)) {
        final classicalResults = await Future.wait<Object?>([
          _listComposers().then<List<MusicComposer>?>(
            (v) => v,
            onError: (_) => null,
          ),
          _listWorks().then<List<MusicWork>?>((v) => v, onError: (_) => null),
        ]);
        final composers = classicalResults[0] as List<MusicComposer>?;
        final works = classicalResults[1] as List<MusicWork>?;
        if (composers != null) {
          _composers = [
            for (final c in composers)
              if (c.name.trim().isNotEmpty) c,
          ];
        }
        if (works != null) {
          _works = [
            for (final w in works)
              if (w.title.trim().isNotEmpty) w,
          ];
        }
      } else if (_isLibrary) {
        _composers = const [];
        _works = const [];
      }
    } catch (e) {
      _error = e;
    }
    if (recentFuture != null) {
      final recent = await recentFuture;
      if (recent != null) _recentlyPlayed = recent;
    }
    if (mostFuture != null) {
      final most = await mostFuture;
      if (most != null) _mostPlayed = most;
    }
    if (playlistsFuture != null) {
      final playlists = await playlistsFuture;
      if (playlists != null) _playlists = playlists;
    }
    notifyListeners();
  }

  /// Creates a new playlist named [name] and refreshes the playlists list.
  /// Returns the thrown error on failure, or null.
  Future<Object?> createPlaylist(
    String name, {
    List<MusicPlaylistTrackRef>? tracks,
  }) async {
    try {
      await _createPlaylist(name, tracks: tracks);
    } catch (e) {
      return e;
    }
    await _refreshPlaylists();
    return null;
  }

  /// Renames the playlist [name] to [newName] and refreshes the list.
  /// Returns the thrown error on failure, or null.
  Future<Object?> renamePlaylist(String name, String newName) async {
    try {
      await _updatePlaylist(name, newName: newName);
    } catch (e) {
      return e;
    }
    await _refreshPlaylists();
    return null;
  }

  /// Deletes the playlist [name] and refreshes the list.
  /// Returns the thrown error on failure, or null.
  Future<Object?> deletePlaylist(String name) async {
    try {
      await _deletePlaylist(name);
    } catch (e) {
      return e;
    }
    await _refreshPlaylists();
    return null;
  }

  /// Creates a new smart playlist and refreshes the playlists list.
  /// Returns the thrown error on failure, or null.
  Future<Object?> createSmartPlaylist(
    String name,
    SmartPlaylistSpec spec,
  ) async {
    try {
      await _createSmartPlaylist(name, spec);
    } catch (e) {
      return e;
    }
    await _refreshPlaylists();
    return null;
  }

  /// Loads a smart playlist's rules and first page for editing from the list.
  Future<SmartPlaylistDetail> getSmartPlaylist(String name) =>
      _getSmartPlaylist(name, offset: 0, limit: 1);

  /// Updates a smart playlist's name and/or rules and refreshes the list.
  Future<Object?> updateSmartPlaylist(
    String name, {
    String? newName,
    SmartPlaylistSpec? spec,
  }) async {
    try {
      await _updateSmartPlaylist(name, newName: newName, spec: spec);
    } catch (e) {
      return e;
    }
    await _refreshPlaylists();
    return null;
  }

  /// Deletes a smart playlist and refreshes the list.
  Future<Object?> deleteSmartPlaylist(String name) async {
    try {
      await _deleteSmartPlaylist(name);
    } catch (e) {
      return e;
    }
    await _refreshPlaylists();
    return null;
  }

  /// Previews unsaved smart playlist rules for the editor dialog.
  Future<SmartPlaylistPreview> previewSmartPlaylist(SmartPlaylistSpec spec) =>
      _previewSmartPlaylist(spec, limit: 10);

  /// Downloads playlist [name] serialized in [format].
  Future<Uint8List> exportPlaylist(
    String name, {
    PlaylistExportFormat format = PlaylistExportFormat.m3u8,
  }) => _exportPlaylist(name, format: format);

  /// Imports a playlist file, refreshes the playlists list on success, and
  /// returns either the [PlaylistImportResult] or the thrown error.
  Future<({PlaylistImportResult? result, Object? error})> importPlaylist(
    Uint8List bytes, {
    String? name,
    String? filename,
    String? format,
    bool keepMissing = true,
  }) async {
    try {
      final result = await _importPlaylist(
        bytes,
        name: name,
        filename: filename,
        format: format,
        keepMissing: keepMissing,
      );
      await _refreshPlaylists();
      return (result: result, error: null);
    } catch (e) {
      return (result: null, error: e);
    }
  }

  Future<void> _refreshPlaylists() async {
    try {
      _playlists = await _listPlaylists();
    } catch (_) {
      return;
    }
    notifyListeners();
  }

  /// Filters [tracks] to [genre], or clears the filter for null, and lists
  /// them again.
  Future<void> filterGenre(String? genre) async {
    _genre = genre;
    notifyListeners();
    try {
      final tracks = await _listTracks(
        albumKey: albumKey,
        artist: artist,
        genre: genre,
      );
      if (_genre != genre) return;
      _tracks = tracks;
      _error = null;
    } catch (e) {
      _error = e;
    }
    notifyListeners();
  }

  /// Searches for [query] once typing pauses for [searchDelay]. Empty text
  /// ends the search.
  void search(String query) {
    _searchTimer?.cancel();
    _query = query.trim();
    _searchError = null;
    if (_query.isEmpty) {
      _results = const [];
      _searching = false;
      notifyListeners();
      return;
    }
    _searching = true;
    notifyListeners();
    _searchTimer = Timer(searchDelay, () => _runSearch(_query));
  }

  Future<void> _runSearch(String query) async {
    try {
      final results = await _search(query);
      if (query != _query) return;
      _results = results;
    } catch (e) {
      if (query != _query) return;
      _results = const [];
      _searchError = e;
    }
    _searching = false;
    notifyListeners();
  }

  /// One sentence each time songs [uploadMusic] sent have all landed, or some
  /// failed: how many were uploaded, or from [Errors] what went wrong.
  Stream<String> get uploadReports => _uploadReports.stream;

  /// [items], dropped on the page, as files to send: a dropped folder's files
  /// keep the folders they were in.
  List<PendingUpload> filesFromDrop(List<DropItem> items) =>
      flattenDroppedItems(
        items,
        // Reached only below the chunking threshold; a larger file goes out
        // a slice at a time and is never read whole (#1629).
        buildUpload: (file, name) async {
          final bytes = await readDroppedFileBytes(file);
          if (bytes == null || bytes.isEmpty) return null;
          return http.MultipartFile.fromBytes('files', bytes, filename: name);
        },
        openChunkSource: openDroppedFileChunkSource,
      ).uploads;

  /// Uploads the audio files among [files] to the [MusicConfig.folderName]
  /// folder, and turns the rest away (#6085). For an admin the folder is at
  /// the top of a drive, and with more than one drive [chooseDrive] picks
  /// which, starting on built-in storage; null when the person closed it.
  /// Anyone else may write only their home, which is on built-in storage
  /// alone, so their folder is `users/<name>/Music` there and no drive is
  /// asked for (#5130). Throws when the drives cannot be listed or the folder
  /// cannot be made; nothing is sent then.
  Future<UploadMusicOutcome?> uploadMusic(
    List<PendingUpload> files, {
    required ChooseMusicDriveFn chooseDrive,
  }) async {
    final songs = [
      for (final f in files)
        if (MusicConfig.isMusic(f.name)) f,
    ];
    final refused = files.length - songs.length;
    if (songs.isEmpty) return (uploaded: 0, refused: refused);
    final isAdmin = _isAdmin();
    final parent = landingPath(isAdmin: isAdmin, username: _currentUsername());
    final serial = !isAdmin
        ? ''
        : await resolveUploadSerial(
            listDevices: listUploadDrives,
            chooseDevice: true,
            pick: (targets, initial, notice) => chooseDrive(
              targets,
              targets.firstWhere(
                (t) => t.serial.isEmpty && t.unavailableReason == null,
                orElse: () => initial,
              ),
              notice,
            ),
          );
    if (serial == null) return null;
    await createFolder(
      parent,
      MusicConfig.folderName,
      serial: serialOrNull(serial),
    );
    _resultsSub ??= _uploadResults.listen(_onUploadResult);
    _uploading = true;
    enqueueUploads(
      uploads: songs,
      uploadPath: joinPath(parent, MusicConfig.folderName),
      serial: serialOrNull(serial),
    );
    return (uploaded: songs.length, refused: refused);
  }

  void _onUploadResult(UploadBatchResult result) {
    if (!_uploading) return;
    _uploading = false;
    _uploadReports.add(uploadReport(result));
    if (result.succeeded > 0) unawaited(refresh());
  }

  /// What to say once an upload run with music in it is over.
  static String uploadReport(UploadBatchResult result) {
    final notUploaded = result.total - result.succeeded - result.declined;
    if (notUploaded > 0) {
      return Errors.musicNotUploaded(
        failed: notUploaded,
        total: result.total,
        reason: result.firstError,
      );
    }
    final uploaded = result.succeeded;
    if (uploaded == 0) return 'No songs were uploaded.';
    return uploaded == 1 ? 'Uploaded 1 song.' : 'Uploaded $uploaded songs.';
  }

  /// Queues a scan of the library, then lists it again so the page shows
  /// the scan under way. Returns the thrown object when the Quark refused,
  /// or null.
  Future<Object?> rescan() async {
    try {
      await _rescan();
    } catch (e) {
      return e;
    }
    await refresh();
    return null;
  }

  @override
  void dispose() {
    _searchTimer?.cancel();
    _events.cancel();
    _resultsSub?.cancel();
    _uploadReports.close();
    super.dispose();
  }
}
