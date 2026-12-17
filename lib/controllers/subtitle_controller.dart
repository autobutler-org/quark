import 'package:flutter/foundation.dart';
import 'package:quark/models/subtitle_preferences.dart';
import 'package:quark/models/subtitle_track.dart';
import 'package:quark/services/subtitle_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show SubtitleAppearance, SubtitleCue;

/// Lists the subtitle files beside a video; see [SubtitleService.list].
typedef ListSubtitles =
    Future<List<SubtitleTrack>> Function(String relPath, {String? serial});

/// Reads and parses one track; see [SubtitleService.fetchCues].
typedef FetchSubtitleCues =
    Future<List<SubtitleCue>> Function(SubtitleTrack track, {String? serial});

/// Reads the account's subtitle choices; see
/// [SubtitleService.loadPreferences].
typedef LoadSubtitlePreferences = Future<SubtitlePreferences> Function();

/// Stores the account's subtitle choices; see
/// [SubtitleService.savePreferences].
typedef SaveSubtitlePreferences =
    Future<void> Function(SubtitlePreferences preferences);

/// The subtitles of one video: the tracks beside it, the one on, its cues,
/// and how they look.
///
/// [load] lists the tracks and reads the account's choices, and turns on the
/// first track in the language the account last picked: a full track before
/// a forced or SDH one. Picking a track ([select]) or a look
/// ([setAppearance]) applies at once and is then saved to the account, so the
/// next video starts the same way. It knows nothing of the player: the page
/// draws [cues] at the player's position.
class SubtitleController extends ChangeNotifier with SafeNotifier {
  /// Creates the controller for the video at [relPath] on [serial].
  SubtitleController({
    required this.relPath,
    this.serial,
    ListSubtitles list = SubtitleService.list,
    FetchSubtitleCues fetchCues = SubtitleService.fetchCues,
    LoadSubtitlePreferences loadPreferences = SubtitleService.loadPreferences,
    SaveSubtitlePreferences savePreferences = SubtitleService.savePreferences,
  }) : _list = list,
       _fetchCues = fetchCues,
       _loadPreferences = loadPreferences,
       _savePreferences = savePreferences;

  /// The video's files-relative path.
  final String relPath;

  /// The video's device; null is the internal drive.
  final String? serial;

  final ListSubtitles _list;
  final FetchSubtitleCues _fetchCues;
  final LoadSubtitlePreferences _loadPreferences;
  final SaveSubtitlePreferences _savePreferences;

  /// The subtitle files beside the video.
  List<SubtitleTrack> get tracks => _tracks;
  List<SubtitleTrack> _tracks = const [];

  /// Whether [load] has not finished.
  bool get isLoading => _isLoading;
  bool _isLoading = true;

  /// Why the tracks could not be listed; null when they were.
  Object? get listError => _listError;
  Object? _listError;

  /// The track on now; null is off.
  SubtitleTrack? get selected => _selected;
  SubtitleTrack? _selected;

  /// The cues of [selected], empty while they load or when it is off.
  List<SubtitleCue> get cues => _cues;
  List<SubtitleCue> _cues = const [];

  /// How subtitle text looks.
  SubtitleAppearance get appearance => _preferences.appearance;
  SubtitlePreferences _preferences = const SubtitlePreferences();

  // Counts track changes, so cues that arrive for a track no longer on are
  // dropped.
  int _generation = 0;

  /// Lists the tracks and reads the account's choices, then turns on the
  /// track they name. Never throws: a video plays without subtitles rather
  /// than not at all. A remembered track whose file cannot be read stays
  /// off.
  Future<void> load() async {
    try {
      _preferences = await _loadPreferences();
    } catch (e) {
      debugPrint('[subtitle_controller.dart] preferences: $e');
    }
    try {
      _tracks = await _list(relPath, serial: serial);
    } catch (e) {
      _listError = e;
    }
    _isLoading = false;
    notifyListeners();
    final remembered = _remembered();
    if (remembered == null) return;
    try {
      await _show(remembered);
    } catch (e) {
      debugPrint('[subtitle_controller.dart] remembered track: $e');
    }
  }

  /// The track [load] turns on: the first available track in the remembered
  /// language, preferring a plain sidecar, then a plain default embedded
  /// track, then any plain track, before a forced or SDH one. Unavailable
  /// tracks are never selected.
  SubtitleTrack? _remembered() {
    final language = _preferences.language;
    if (language == null) return null;
    final matching = _tracks.where(
      (t) => t.isAvailable && t.preferenceLanguage == language,
    );
    final plain = matching.where((t) => !t.forced && !t.hearingImpaired);
    return plain.where((t) => !t.embedded).firstOrNull ??
        plain.where((t) => t.isDefault).firstOrNull ??
        plain.firstOrNull ??
        matching.firstOrNull;
  }

  /// Turns on the track with [trackId], or turns subtitles off for null,
  /// and remembers the choice for the account. Unavailable tracks are ignored.
  /// Throws when the track's cues cannot be read (it is then off again) or the
  /// choice cannot be saved (it still applies here).
  Future<void> select(String? trackId) async {
    final track = trackId == null
        ? null
        : _tracks.where((t) => t.id == trackId).firstOrNull;
    if (track != null && track.unavailable) return;
    _preferences = _preferences.copyWith(language: track?.preferenceLanguage);
    final saved = _savePreferences(_preferences);
    try {
      if (track == null) {
        _generation++;
        _selected = null;
        _cues = const [];
        notifyListeners();
      } else {
        await _show(track);
      }
    } finally {
      // Awaited either way, so a failed save is never left unhandled.
      await saved;
    }
  }

  /// Applies [appearance] and remembers it for the account. Throws when it
  /// cannot be saved; it still applies here.
  Future<void> setAppearance(SubtitleAppearance appearance) {
    _preferences = _preferences.copyWith(
      language: _preferences.language,
      appearance: appearance,
    );
    notifyListeners();
    return _savePreferences(_preferences);
  }

  /// Turns [track] on and reads its cues. If they cannot be read the track
  /// goes off again and the failure is rethrown.
  Future<void> _show(SubtitleTrack track) async {
    final generation = ++_generation;
    _selected = track;
    _cues = const [];
    notifyListeners();
    try {
      final cues = await _fetchCues(track, serial: serial);
      if (generation != _generation) return;
      _cues = cues;
    } catch (_) {
      if (generation != _generation) return;
      _selected = null;
      rethrow;
    } finally {
      if (generation == _generation) notifyListeners();
    }
  }
}

/// Builds the [SubtitleController] for the video at [relPath] on [serial].
typedef CreateSubtitles =
    SubtitleController Function(String relPath, String? serial);

/// The [CreateSubtitles] that reads the Quark.
SubtitleController subtitlesFromQuark(String relPath, String? serial) =>
    SubtitleController(relPath: relPath, serial: serial);
