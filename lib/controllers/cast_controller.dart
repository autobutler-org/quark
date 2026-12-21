import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/models/cast_state.dart';
import 'package:quark/models/slideshow_photo.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/cast_service.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark_widgets/quark_widgets.dart' show CastTarget;

/// Starts a cast on the Quark; [CastService.start] by default.
typedef StartCast =
    Future<CastState> Function({
      required String targetId,
      required List<({String serial, String relPath})> photos,
      required int startIndex,
      required int intervalSeconds,
    });

/// Knows which TVs photos can be cast to and what is being cast (#4191).
///
/// One [instance] serves the whole app, because the cast runs on the Quark and
/// goes on while its remote is closed. Photos asks it to [findTargets], and
/// every Cast button shows only while [canCast]. The remote calls [watch]
/// while it is open, since the TV moves on by itself.
class CastController extends ChangeNotifier {
  CastController({
    Future<List<CastTarget>> Function() listTargets = CastService.targets,
    Future<CastState?> Function() loadCurrent = CastService.current,
    StartCast startCast = CastService.start,
    Future<CastState> Function(String action) sendCommand = CastService.command,
    Future<void> Function() stopCast = CastService.stop,
    String? Function() activeHost = _activeHost,
  }) : _listTargets = listTargets,
       _loadCurrent = loadCurrent,
       _startCast = startCast,
       _sendCommand = sendCommand,
       _stopCast = stopCast,
       _host = activeHost;

  /// The app's own.
  static CastController instance = CastController();

  /// How long a search's answer is good for before [findTargets] asks again.
  static const Duration searchEvery = Duration(minutes: 1);

  /// How often [watch] asks what the TV shows.
  static const Duration pollEvery = Duration(seconds: 2);

  /// Seconds each photo shows when cast from the grid.
  static const int defaultIntervalSeconds = 5;

  final Future<List<CastTarget>> Function() _listTargets;
  final Future<CastState?> Function() _loadCurrent;
  final StartCast _startCast;
  final Future<CastState> Function(String action) _sendCommand;
  final Future<void> Function() _stopCast;
  final String? Function() _host;

  List<CastTarget> _targets = const [];
  CastState? _current;
  String? _startingId;
  Object? _startError;
  Object? _error;
  String? _searchedHost;
  DateTime? _searchedAt;
  Timer? _poll;

  /// Bumped by every change this app makes, so a poll sent before one cannot
  /// undo it on landing.
  int _changes = 0;

  /// The TVs on the active Quark's network.
  List<CastTarget> get targets => _targets;

  /// What is being cast, or null for nothing.
  CastState? get current => _current;

  /// Whether there is a TV to cast to, which is what shows a Cast button.
  bool get canCast => _targets.isNotEmpty || _current != null;

  /// The id of the TV a cast is starting on, or null.
  String? get startingId => _startingId;

  /// Why the last cast could not start, or null.
  Object? get startError => _startError;

  /// Why the last press on the remote did nothing, or null.
  Object? get error => _error;

  /// Whether a TV can show [photo]: a still photo the Quark holds.
  static bool canShow(SlideshowPhoto photo) =>
      photo.relPath != null && fileKindForName(photo.name) != FileKind.video;

  /// Looks for TVs, unless it did within [searchEvery] on the same Quark, and
  /// for a cast already running. A Quark that cannot say has none.
  Future<void> findTargets() async {
    final host = _host();
    final at = _searchedAt;
    if (host == _searchedHost &&
        at != null &&
        DateTime.now().difference(at) < searchEvery) {
      return;
    }
    if (host != _searchedHost) {
      _targets = const [];
      _current = null;
      notifyListeners();
    }
    _searchedHost = host;
    _searchedAt = DateTime.now();
    List<CastTarget> targets;
    CastState? current;
    try {
      current = await _loadCurrent();
      targets = await _listTargets();
    } catch (e) {
      debugPrint('[cast_controller.dart] findTargets error: $e');
      targets = const [];
    }
    if (host != _host()) return;
    _targets = targets;
    _current = current;
    notifyListeners();
  }

  /// Casts the [photos] a TV can show to [targetId], from [startIndex] in the
  /// list given. False when it could not start, with why in [startError].
  Future<bool> start(
    String targetId, {
    required List<SlideshowPhoto> photos,
    int startIndex = 0,
    int intervalSeconds = defaultIntervalSeconds,
  }) async {
    _startingId = targetId;
    _startError = null;
    notifyListeners();
    try {
      final started = await _startCast(
        targetId: targetId,
        photos: [
          for (final photo in photos)
            if (canShow(photo))
              (serial: photo.serial ?? '', relPath: photo.relPath!),
        ],
        startIndex: photos.take(startIndex).where(canShow).length,
        intervalSeconds: intervalSeconds,
      );
      _changes++;
      _current = started;
      _error = null;
    } catch (e) {
      _startError = e;
    }
    _startingId = null;
    notifyListeners();
    return _startError == null;
  }

  /// Forgets why the last cast could not start, for a picker opening afresh.
  void clearStartError() => _startError = null;

  /// Shows the next photo on the TV.
  Future<void> next() => _command('next');

  /// Shows the previous photo on the TV.
  Future<void> previous() => _command('previous');

  /// Pauses or resumes the TV.
  Future<void> togglePlaying() =>
      _command(_current?.playing ?? false ? 'pause' : 'resume');

  Future<void> _command(String action) async {
    final change = ++_changes;
    try {
      final state = await _sendCommand(action);
      if (change != _changes) return;
      _current = state;
      _error = null;
    } catch (e) {
      if (change != _changes) return;
      _error = e;
    }
    notifyListeners();
  }

  /// Ends the cast. False when the Quark could not be told, with why in
  /// [error]; the cast is then still running.
  Future<bool> stop() async {
    _changes++;
    try {
      await _stopCast();
      _current = null;
      _error = null;
    } catch (e) {
      _error = e;
    }
    notifyListeners();
    return _error == null;
  }

  /// Follows the TV until [unwatch].
  void watch() {
    _poll?.cancel();
    _poll = Timer.periodic(pollEvery, (_) => unawaited(refreshCurrent()));
  }

  /// Stops following the TV.
  void unwatch() => _poll?.cancel();

  /// Asks the Quark what the TV shows. A failed ask keeps the last answer.
  Future<void> refreshCurrent() async {
    final change = _changes;
    try {
      final current = await _loadCurrent();
      if (change != _changes) return;
      _current = current;
      notifyListeners();
    } catch (e) {
      debugPrint('[cast_controller.dart] refreshCurrent error: $e');
    }
  }

  @override
  void dispose() {
    unwatch();
    super.dispose();
  }

  static String? _activeHost() => AppSettings.instance.activeHost;
}
