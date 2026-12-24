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

/// The audio player's lyrics (#4767): what [load] last asked for, mapped into
/// the lines `MusicLyricsView` shows, along with whether the caller can edit
/// or embed lyrics for the track. They come from the Quark's own files;
/// loading them looks nothing up online (`LyricsLookupController` is the
/// search a person asks for).
///
/// A load overtaken by a later one, as when the queue moves on while the
/// lyrics are still coming, is dropped, so the lines are always the current
/// track's.
class LyricsController extends ChangeNotifier {
  /// Creates a controller reading lyrics through [fetch]; a test passes a
  /// fake.
  LyricsController({LyricsFetcher? fetch})
    : _fetch = fetch ?? MusicService.lyrics;

  final LyricsFetcher _fetch;

  /// The track [load] last asked for.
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

  /// Fetches [track]'s lyrics, unless they are already loaded or loading.
  Future<void> load(MusicTrack track) async {
    final current = _track;
    if (current != null &&
        current.relPath == track.relPath &&
        current.serial == track.serial &&
        _error == null) {
      return;
    }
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
    _isLoading = false;
    _error = error;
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

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
