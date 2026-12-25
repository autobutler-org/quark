import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/models/classical_music.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/music_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// Lists works, optionally filtered to one composer.
typedef ListClassicalWorksFn =
    Future<List<MusicWork>> Function({String? composer});

/// Lists tracks filtered to one composer.
typedef ListClassicalComposerTracksFn =
    Future<List<MusicTrack>> Function({String? composer});

/// Fetches one work and every readable recording of it.
typedef GetClassicalWorkFn = Future<MusicWorkDetail> Function(String workKey);

/// Fetches every part one musician plays in the library.
typedef GetClassicalPersonFn = Future<MusicPersonDetail> Function(String name);

/// State behind [ClassicalComposerPage]: one composer's grouped works and any
/// tracks credited to that composer without a `WORK` tag so a composer page
/// never comes back empty (#2995).
class ClassicalComposerController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller for [composer]. Service calls are injectable for
  /// unit and widget tests.
  ClassicalComposerController({
    required this.composer,
    ListClassicalWorksFn listWorks = MusicService.listWorks,
    ListClassicalComposerTracksFn listTracks = _defaultListComposerTracks,
    Stream<FileEvent>? events,
  }) : _listWorks = listWorks,
       _listTracks = listTracks {
    _events = (events ?? EventsService.instance.events).listen((event) {
      if (event.kind == 'music_library_changed' || event.kind == 'resync') {
        refresh();
      }
    });
  }

  static Future<List<MusicTrack>> _defaultListComposerTracks({
    String? composer,
  }) => MusicService.listTracks(composer: composer);

  /// Composer display name.
  final String composer;

  final ListClassicalWorksFn _listWorks;
  final ListClassicalComposerTracksFn _listTracks;
  late final StreamSubscription<FileEvent> _events;

  List<MusicWork> _works = const [];
  List<MusicTrack> _tracks = const [];
  bool _loaded = false;
  Object? _error;

  /// Grouped works credited to [composer].
  List<MusicWork> get works => _works;

  /// Every readable track credited to [composer].
  List<MusicTrack> get tracks => _tracks;

  /// Tracks credited to [composer] that carry no grouped work key.
  List<MusicTrack> get otherTracks => [
    for (final t in _tracks)
      if (t.workKey.isEmpty) t,
  ];

  /// Whether at least one load attempt has completed.
  bool get loaded => _loaded;

  /// Last refresh error, or null after a successful refresh.
  Object? get error => _error;

  /// Refreshes this composer's works and tracks from the Quark.
  Future<void> refresh() async {
    try {
      final results = await Future.wait<Object>([
        _listWorks(composer: composer),
        _listTracks(composer: composer),
      ]);
      _works = results[0] as List<MusicWork>;
      _tracks = results[1] as List<MusicTrack>;
      _error = null;
    } catch (e) {
      _error = e;
    } finally {
      _loaded = true;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _events.cancel();
    super.dispose();
  }
}

/// State behind [ClassicalWorkPage]: one composition and all readable
/// recordings of it, plus which long recordings are expanded (#2995).
class ClassicalWorkController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller for [workKey]. Service calls are injectable for
  /// tests.
  ClassicalWorkController({
    required this.workKey,
    GetClassicalWorkFn getWork = MusicService.getWork,
    Stream<FileEvent>? events,
  }) : _getWork = getWork {
    _events = (events ?? EventsService.instance.events).listen((event) {
      if (event.kind == 'music_library_changed' || event.kind == 'resync') {
        refresh();
      }
    });
  }

  /// Canonical work key.
  final String workKey;

  final GetClassicalWorkFn _getWork;
  late final StreamSubscription<FileEvent> _events;

  MusicWorkDetail? _detail;
  bool _loaded = false;
  Object? _error;
  final Set<String> _expandedRecordings = <String>{};

  /// Loaded work detail and recordings, or null before load / on error.
  MusicWorkDetail? get detail => _detail;

  /// Whether at least one load attempt has completed.
  bool get loaded => _loaded;

  /// Last refresh error, or null after a successful refresh.
  Object? get error => _error;

  /// Whether [recordingKey] is currently expanded to show all movements.
  bool isExpanded(String recordingKey) =>
      _expandedRecordings.contains(recordingKey);

  /// Toggles whether [recordingKey] shows all movements.
  void toggleExpanded(String recordingKey) {
    if (!_expandedRecordings.remove(recordingKey)) {
      _expandedRecordings.add(recordingKey);
    }
    notifyListeners();
  }

  /// Fetches the work detail and its recordings from the Quark.
  Future<void> refresh() async {
    try {
      _detail = await _getWork(workKey);
      _error = null;
    } catch (e) {
      _error = e;
    } finally {
      _loaded = true;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _events.cancel();
    super.dispose();
  }
}

/// The classical side of [MusicArtistPage]: the works one musician composed
/// and the recordings they conducted or performed on (#2995), so a person
/// who is both a composer and a conductor has one page for both.
///
/// A name with no credits at all is not an error: the Quark answers 404 and
/// the lists stay empty, which is what an ordinary album artist's page with
/// no classical tags looks like.
class ClassicalPersonController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller for the musician [name]. Service calls are
  /// injectable for tests.
  ClassicalPersonController({
    required this.name,
    GetClassicalPersonFn getPerson = MusicService.getPerson,
    Stream<FileEvent>? events,
  }) : _getPerson = getPerson {
    _events = (events ?? EventsService.instance.events).listen((event) {
      if (event.kind == 'music_library_changed' || event.kind == 'resync') {
        refresh();
      }
    });
  }

  /// The musician's name as credited.
  final String name;

  final GetClassicalPersonFn _getPerson;
  late final StreamSubscription<FileEvent> _events;

  MusicPersonDetail? _detail;
  Object? _error;

  /// The works this musician composed, empty until loaded.
  List<MusicWork> get worksComposed => _detail?.worksComposed ?? const [];

  /// The recordings this musician conducted or performed on, one entry per
  /// part they played, empty until loaded.
  List<MusicPersonRecording> get recordingsPerformed =>
      _detail?.recordingsPerformed ?? const [];

  /// Whether the musician has any composed work or performed recording.
  bool get hasCredits =>
      worksComposed.isNotEmpty || recordingsPerformed.isNotEmpty;

  /// Last refresh error, or null after a successful refresh or when the
  /// Quark knows no such musician.
  Object? get error => _error;

  /// Fetches the musician's works and recordings from the Quark.
  Future<void> refresh() async {
    try {
      _detail = await _getPerson(name);
      _error = null;
    } on ApiException catch (e) {
      if (e.statusCode == 404) _detail = null;
      _error = e.statusCode == 404 ? null : e;
    } catch (e) {
      _error = e;
    } finally {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _events.cancel();
    super.dispose();
  }
}
