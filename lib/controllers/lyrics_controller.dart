import 'package:material_ui/material_ui.dart';
import 'package:quark/models/music_lyrics.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/services/music_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Fetches the lyrics of the file at a path on a drive (null for the
/// internal one), null when it has none.
typedef LyricsFetcher =
    Future<MusicLyrics?> Function({required String relPath, String? serial});

/// The audio player's lyrics (#4767): what [load] last asked for, mapped into
/// the lines `MusicLyricsView` shows. They come from the Quark's own files;
/// nothing is looked up online.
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

  /// Whether every line carries its time.
  bool get synced => _synced;
  bool _synced = false;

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
    _synced = false;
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
    _synced = lyrics?.synced ?? false;
    _lines = [
      for (final line
          in lyrics?.lines ?? const <({Duration time, String text})>[])
        MusicLyricLine(time: line.time, text: line.text),
    ];
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
