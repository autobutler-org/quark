import 'package:material_ui/material_ui.dart';
import 'package:quark/models/music_lyrics.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/services/music_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Fetches the lyrics of the file at a path on a drive (null for the
/// internal one), or null when a test fixture has none.
typedef LyricsFetcher =
    Future<MusicLyrics?> Function({required String relPath, String? serial});

/// Saves text as the lyrics of the file at a path on a drive (null for the
/// internal one) and returns them as the Quark now reads them.
typedef LyricsSaver =
    Future<MusicLyrics> Function({
      required String relPath,
      required String text,
      String? serial,
    });

/// Removes the lyrics file beside the file at a path on a drive (null for
/// the internal one).
typedef LyricsRemover =
    Future<void> Function({required String relPath, String? serial});

/// The audio player's lyrics (#4767): what [load] last asked for, mapped into
/// the lines `MusicLyricsView` shows, along with whether the caller can edit
/// or embed lyrics for the track. They come from the Quark's own files;
/// loading them looks nothing up online (`LyricsLookupController` is the
/// search a person asks for).
///
/// A load overtaken by a later one, as when the queue moves on while the
/// lyrics are still coming, is dropped, so the lines are always the current
/// track's.
///
/// [save] and [remove] change a track's lyrics for the editor (#5445). Each
/// names its track, so an edit begun before the queue moved on still lands on
/// the song it was opened for, and only changes what is shown when that song
/// is still the current one.
class LyricsController extends ChangeNotifier {
  /// Creates a controller reading lyrics through [fetch], saving through
  /// [save] and removing through [remove]; a test passes fakes.
  LyricsController({
    LyricsFetcher? fetch,
    LyricsSaver save = MusicService.saveLyrics,
    LyricsRemover remove = MusicService.deleteLyrics,
  }) : _fetch = fetch ?? MusicService.lyrics,
       _save = save,
       _remove = remove;

  final LyricsFetcher _fetch;
  final LyricsSaver _save;
  final LyricsRemover _remove;

  /// The track [load] last asked for, or null before the first load.
  MusicTrack? get track => _track;
  MusicTrack? _track;

  /// Counts loads, so a load overtaken by a later one gives up.
  int _loads = 0;

  bool _disposed = false;

  /// Whether the lyrics are being fetched.
  bool get isLoading => _isLoading;
  bool _isLoading = false;

  /// What went wrong, for the user to read, or null.
  String? get error => _error;
  String? _error;

  /// Where the lyrics came from: `lrc`, `embedded`, `txt`, or empty when none.
  String get source => _source;
  String _source = '';

  /// Whether every line carries its time.
  bool get synced => _synced;
  bool _synced = false;

  /// Whether the caller has write access to edit lyrics for the current track.
  bool get editable => _editable;
  bool _editable = false;

  /// Whether the current track supports embedding lyrics in its audio tags and
  /// the caller has write access.
  bool get canEmbed => _canEmbed;
  bool _canEmbed = false;

  /// The lines, empty when the track has none.
  List<MusicLyricLine> get lines => _lines;
  List<MusicLyricLine> _lines = const [];

  /// Whether [save] or [remove] is running.
  bool get isSaving => _isSaving;
  bool _isSaving = false;

  /// Why the last [save] or [remove] failed, for the user to read, or null.
  String? get saveError => _saveError;
  String? _saveError;

  /// Whether the lyrics shown are a lyrics file beside the track, the one
  /// thing [remove] takes away. Lyrics inside the audio file stay put.
  bool get canRemove => _source == 'lrc';

  /// The lyrics as text for the editor, one line per line. Synced lines each
  /// start with their time as `[mm:ss.xx]`, which is how the Quark reads them
  /// back, so fixing a word keeps the timing.
  String get editText => [
    for (final line in _lines)
      _synced ? '${_stamp(line.time)}${line.text}' : line.text,
  ].join('\n');

  static String _stamp(Duration time) {
    final cs = time.inMilliseconds ~/ 10;
    String two(int n) => n.toString().padLeft(2, '0');
    return '[${two(cs ~/ 6000)}:${two(cs ~/ 100 % 60)}.${two(cs % 100)}]';
  }

  bool _isCurrent(MusicTrack track) =>
      _track?.relPath == track.relPath && _track?.serial == track.serial;

  /// Fetches [track]'s lyrics, unless they are already loaded or loading.
  Future<void> load(MusicTrack track) async {
    if (_isCurrent(track) && _error == null) return;
    _track = track;
    final load = ++_loads;
    _isLoading = true;
    _error = null;
    _source = '';
    _synced = false;
    _editable = false;
    _canEmbed = false;
    _lines = const [];
    notifyListeners();
    MusicLyrics? lyrics;
    String? error;
    try {
      lyrics = await _fetch(
        relPath: track.relPath,
        serial: track.serial.isEmpty ? null : track.serial,
      );
    } catch (e) {
      error = Errors.message(e, 'load the lyrics');
    }
    if (_disposed || load != _loads) return;
    _error = error;
    _show(lyrics);
  }

  /// Shows [lyrics] as the current track's and ends any load.
  void _show(MusicLyrics? lyrics) {
    _isLoading = false;
    _source = lyrics?.source ?? '';
    _synced = lyrics?.synced ?? false;
    _editable = lyrics?.editable ?? false;
    _canEmbed = lyrics?.canEmbed ?? false;
    _lines = [
      for (final line
          in lyrics?.lines ?? const <({Duration time, String text})>[])
        MusicLyricLine(time: line.time, text: line.text),
    ];
    notifyListeners();
  }

  /// Fetches the current track's lyrics again, as after lyrics were saved
  /// for it.
  Future<void> reload() async {
    final track = _track;
    if (track == null) return;
    _track = null;
    await load(track);
  }

  /// Forgets the last [save] or [remove] failure without telling listeners,
  /// for the editor to call as it opens.
  void clearSaveError() => _saveError = null;

  /// Saves [text] as [track]'s lyrics and, when [track] is still the current
  /// one, shows them. Returns whether it worked; a failure sets [saveError].
  Future<bool> save(MusicTrack track, String text) => _edit(() async {
    final lyrics = await _save(
      relPath: track.relPath,
      serial: track.serial.isEmpty ? null : track.serial,
      text: text,
    );
    if (_disposed || !_isCurrent(track)) return;
    // A load still on its way would bring back what was there before.
    _loads++;
    _error = null;
    _show(lyrics);
  }, (e) => Errors.lyricsSave(e, 'save the lyrics'));

  /// Removes [track]'s lyrics file and, when [track] is still the current
  /// one, loads what the Quark reads next: lyrics inside the audio file, or
  /// none. Returns whether it worked; a failure sets [saveError].
  Future<bool> remove(MusicTrack track) => _edit(() async {
    await _remove(
      relPath: track.relPath,
      serial: track.serial.isEmpty ? null : track.serial,
    );
    if (_disposed || !_isCurrent(track)) return;
    await reload();
  }, (e) => Errors.message(e, 'remove the lyrics'));

  /// Runs one change at a time, with [isSaving] set while it runs and
  /// [saveError] set to [describe]'s sentence when it fails.
  Future<bool> _edit(
    Future<void> Function() change,
    String Function(Object error) describe,
  ) async {
    if (_isSaving) return false;
    _isSaving = true;
    _saveError = null;
    notifyListeners();
    try {
      await change();
    } catch (e) {
      _saveError = describe(e);
    }
    if (_disposed) return false;
    _isSaving = false;
    notifyListeners();
    return _saveError == null;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
