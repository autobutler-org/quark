import 'package:material_ui/material_ui.dart';
import 'package:quark/models/lyrics_lookup.dart';
import 'package:quark/models/music_lyrics.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/services/lyrics_lookup_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Looks one song up, sending only the details given.
typedef LyricsLookupSearch =
    Future<LyricsLookupResult> Function({
      required String relPath,
      required String title,
      required String artist,
      String serial,
      String album,
      Duration length,
    });

/// Saves the lyrics last found for the file at a path.
typedef LyricsLookupSave =
    Future<MusicLyrics> Function({required String relPath, String serial});

/// The audio player's online lyrics lookup for the track on screen: whether
/// the household allows it, and the steps `LyricsLookupPanel` shows — the
/// offer, the details to confirm, the search, and what was found.
///
/// Nothing is sent by [show], [start] or [loadSettings]. Only [search] asks
/// the Quark to look the song up, with the details the person confirmed, and
/// only [save] keeps what was found. A search overtaken by another track is
/// dropped.
class LyricsLookupController extends ChangeNotifier with SafeNotifier {
  /// Creates the controller. [onSaved] runs after lyrics were saved, for the
  /// player to load them. A test passes fakes for the service calls.
  LyricsLookupController({
    this.onSaved,
    Future<LyricsLookupSettings> Function() getSettings =
        LyricsLookupService.getSettings,
    LyricsLookupSearch search = LyricsLookupService.lookup,
    LyricsLookupSave save = LyricsLookupService.save,
  }) : _getSettings = getSettings,
       _search = search,
       _save = save;

  /// Called after [save] kept the lyrics with the track.
  final VoidCallback? onSaved;

  final Future<LyricsLookupSettings> Function() _getSettings;
  final LyricsLookupSearch _search;
  final LyricsLookupSave _save;

  LyricsLookupSettings _settings = const LyricsLookupSettings();
  bool _settingsLoaded = false;
  MusicTrack? _track;

  /// Counts tracks shown, so a search overtaken by another track gives up.
  int _shows = 0;

  /// Whether the household allows the lookup. Off until [loadSettings] says
  /// otherwise, and off when it cannot be read.
  bool get enabled => _settings.enabled && _track != null;

  /// The lyrics service's name.
  String get service => _settings.service;

  /// The lyrics service's address.
  String get host => _settings.host;

  /// The step the person is at.
  LyricsLookupStage get stage => _stage;
  LyricsLookupStage _stage = LyricsLookupStage.offer;

  /// The song's details: the track's own until the person edits them.
  LyricsLookupDetails get details => _details;
  LyricsLookupDetails _details = const LyricsLookupDetails();

  /// The lyrics found, empty until a search finds some.
  List<MusicLyricLine> get lines => _lines;
  List<MusicLyricLine> _lines = const [];

  /// Whether [save] is running.
  bool get isSaving => _isSaving;
  bool _isSaving = false;

  /// The last failure, worded for the user, or null.
  String? get error => _error;
  String? _error;

  /// What a lookup would send for [track]: its tags, never its file name.
  /// The library titles an untagged file after its name, so a title that is
  /// only the file's name, or a track with no artist, starts blank for the
  /// person to fill in.
  static LyricsLookupDetails detailsFor(MusicTrack track) {
    final name = track.relPath.split('/').last;
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    final tagged =
        track.artist.trim().isNotEmpty &&
        track.title.trim().isNotEmpty &&
        track.title.trim() != stem &&
        track.title.trim() != name;
    return LyricsLookupDetails(
      title: tagged ? track.title.trim() : '',
      artist: track.artist.trim(),
      album: track.album.trim(),
      length: Duration(milliseconds: track.durationMs),
    );
  }

  /// Reads the household's switch, once. A failure leaves the lookup off.
  Future<void> loadSettings() async {
    if (_settingsLoaded) return;
    _settingsLoaded = true;
    try {
      _settings = await _getSettings();
    } catch (_) {
      _settingsLoaded = false;
    }
    notifyListeners();
  }

  /// Starts over for [track], unless it is already the one shown.
  void show(MusicTrack track) {
    final current = _track;
    if (current != null &&
        current.relPath == track.relPath &&
        current.serial == track.serial) {
      return;
    }
    _track = track;
    _shows++;
    _details = detailsFor(track);
    _reset();
  }

  /// Opens the details for the person to check. Sends nothing.
  void start() {
    _stage = LyricsLookupStage.confirm;
    _error = null;
    notifyListeners();
  }

  /// Goes back to the offer.
  void cancel() => _reset();

  void _reset() {
    _stage = LyricsLookupStage.offer;
    _lines = const [];
    _error = null;
    _isSaving = false;
    notifyListeners();
  }

  /// Looks the song up with the [confirmed] details. A failure returns to
  /// the details with [error] set.
  Future<void> search(LyricsLookupDetails confirmed) async {
    final track = _track;
    if (track == null || !confirmed.isComplete) return;
    final shown = _shows;
    _details = confirmed;
    _stage = LyricsLookupStage.searching;
    _error = null;
    notifyListeners();
    try {
      final result = await _search(
        relPath: track.relPath,
        serial: track.serial,
        title: confirmed.title.trim(),
        artist: confirmed.artist.trim(),
        album: confirmed.album.trim(),
        length: confirmed.length,
      );
      if (shown != _shows) return;
      _lines = [
        for (final line in result.lines)
          MusicLyricLine(time: line.time, text: line.text),
      ];
      _stage = switch (result.outcome) {
        LyricsLookupOutcome.found => LyricsLookupStage.found,
        LyricsLookupOutcome.notFound => LyricsLookupStage.notFound,
        LyricsLookupOutcome.instrumental => LyricsLookupStage.instrumental,
      };
    } catch (e) {
      if (shown != _shows) return;
      _stage = LyricsLookupStage.confirm;
      _error = Errors.lyricsLookup(e, 'look up the lyrics');
    }
    notifyListeners();
  }

  /// Keeps the lyrics found with the track, then calls [onSaved]. A failure
  /// stays on what was found with [error] set.
  Future<void> save() async {
    final track = _track;
    if (track == null || _stage != LyricsLookupStage.found || _isSaving) return;
    final shown = _shows;
    _isSaving = true;
    _error = null;
    notifyListeners();
    try {
      await _save(relPath: track.relPath, serial: track.serial);
      if (shown != _shows) return;
      _reset();
      onSaved?.call();
    } catch (e) {
      if (shown != _shows) return;
      _isSaving = false;
      _error = Errors.lyricsLookup(e, 'save the lyrics');
      notifyListeners();
    }
  }
}
