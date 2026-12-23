import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/models/job.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/jobs_service.dart';
import 'package:quark/services/map_pack_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// The admin's offline map setting (#4278): which regions the Quark's map
/// catalog offers, which one is installed, downloading one as a
/// `map-pack-install` job and following its progress, and removing it.
///
/// The region is picked by name; nothing here looks at where photos were
/// taken. `map_pack_changed` and `resync` events load again, and the install
/// job's `job_*` events move [installProgress]. A slow load cannot overwrite
/// a newer one.
///
/// Service calls arrive as function parameters defaulting to the real static
/// methods, so a test passes fakes without a mocking library.
class OfflineMapController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller. [events] defaults to the app's event stream.
  OfflineMapController({
    Future<MapPackCatalog> Function() fetchCatalog =
        MapPackService.fetchCatalog,
    Future<int> Function(String packId) install = MapPackService.install,
    Future<void> Function() remove = MapPackService.remove,
    Future<List<Job>> Function({required List<String> kinds}) listJobs =
        JobsService.listJobs,
    Stream<FileEvent>? events,
  }) : _fetchCatalog = fetchCatalog,
       _install = install,
       _remove = remove,
       _listJobs = listJobs,
       _eventStream = events;

  final Future<MapPackCatalog> Function() _fetchCatalog;
  final Future<int> Function(String packId) _install;
  final Future<void> Function() _remove;
  final Future<List<Job>> Function({required List<String> kinds}) _listJobs;
  final Stream<FileEvent>? _eventStream;
  StreamSubscription<FileEvent>? _events;

  List<MapPack> _packs = const [];
  InstalledMapPack? _installed;
  String? _selectedId;
  int? _jobId;
  double? _installProgress;
  Object? _error;
  String _errorAction = '';
  bool _hasLoaded = false;
  bool _isLoading = false;
  bool _isWorking = false;
  bool _justQueued = false;
  int _generation = 0;

  /// The regions the catalog offers.
  List<MapPack> get packs => _packs;

  /// The installed map, or null when there is none.
  InstalledMapPack? get installed => _installed;

  /// The region picked in the list, or null before the catalog loads.
  MapPack? get selected {
    for (final pack in _packs) {
      if (pack.id == _selectedId) return pack;
    }
    return null;
  }

  /// How far the running download is, from 0 to 1, or null when none is
  /// running.
  double? get installProgress => _installProgress;

  /// Whether a download was just queued from here, so the page can say its
  /// progress also shows in Jobs.
  bool get justQueued => _justQueued;

  /// Why the last load, install or removal failed, or null. The page words
  /// it with [errorAction].
  Object? get error => _error;

  /// What failed, as a verb phrase for `Errors.message`.
  String get errorAction => _errorAction;

  /// Whether the catalog has loaded at least once, so [installed] and [packs]
  /// reflect an answer from the Quark rather than initial defaults.
  bool get hasLoaded => _hasLoaded;

  /// Whether the catalog loaded with no regions available to download.
  bool get hasNoRegions => _hasLoaded && _error == null && _packs.isEmpty;

  /// Whether the first load is in flight.
  bool get isLoading => _isLoading;

  /// Whether an install or removal call is in flight.
  bool get isWorking => _isWorking;

  /// Whether the catalog has a different version of the installed region.
  bool get updateAvailable {
    final installed = _installed;
    if (installed == null || !installed.isFromCatalog) return false;
    return _packs.any(
      (p) => p.id == installed.id && p.version != installed.version,
    );
  }

  /// Whether the picked region is already installed at the catalog's
  /// version, so downloading it again would change nothing.
  bool get selectedIsCurrent {
    final pack = selected;
    final installed = _installed;
    return pack != null &&
        installed != null &&
        pack.id == installed.id &&
        pack.version == installed.version;
  }

  /// Follows map and job events and loads. Calling it again only loads.
  Future<void> start() {
    _events ??= (_eventStream ?? EventsService.instance.events).listen(
      _onEvent,
    );
    return load();
  }

  /// Fetches the catalog, the installed map and any download under way.
  Future<void> load() async {
    final generation = ++_generation;
    if (_packs.isEmpty && _installed == null) {
      _isLoading = true;
      notifyListeners();
    }
    try {
      final catalog = await _fetchCatalog();
      final jobs = await _listJobs(kinds: const [JobKinds.mapPackInstall]);
      if (!_current(generation)) return;
      _packs = catalog.packs;
      _installed = catalog.installed;
      _hasLoaded = true;
      _error = null;
      if (selected == null) {
        final installedId = catalog.installed?.id;
        _selectedId = _packs.any((p) => p.id == installedId)
            ? installedId
            : (_packs.isEmpty ? null : _packs.first.id);
      }
      final active = jobs.where(
        (j) => j.status == JobStatus.pending || j.status == JobStatus.running,
      );
      if (active.isNotEmpty) {
        _jobId = active.first.id;
        _installProgress = active.first.progress;
      } else if (_jobId != null) {
        _jobId = null;
        _installProgress = null;
      }
    } catch (error) {
      if (!_current(generation)) return;
      _error = error;
      _errorAction = 'load the map catalog';
    } finally {
      if (_current(generation)) {
        _isLoading = false;
        notifyListeners();
      }
    }
  }

  /// Picks the region to download.
  void select(String? id) {
    if (id == null || id == _selectedId) return;
    _selectedId = id;
    notifyListeners();
  }

  /// Queues the download of the picked region.
  Future<void> install() async {
    final pack = selected;
    if (pack == null || _isWorking || _installProgress != null) return;
    _isWorking = true;
    _error = null;
    notifyListeners();
    try {
      final jobId = await _install(pack.id);
      if (isDisposed) return;
      _jobId = jobId;
      _installProgress = 0;
      _justQueued = true;
    } catch (error) {
      _error = error;
      _errorAction = 'download the map';
    } finally {
      _isWorking = false;
      notifyListeners();
    }
  }

  /// Deletes the installed map.
  Future<void> remove() async {
    if (_isWorking) return;
    _isWorking = true;
    _error = null;
    notifyListeners();
    // A load already in flight answered before the removal; drop it.
    ++_generation;
    try {
      await _remove();
      _installed = null;
    } catch (error) {
      _error = error;
      _errorAction = 'remove the map';
    } finally {
      _isWorking = false;
      notifyListeners();
    }
  }

  void _onEvent(FileEvent event) {
    if (event.kind == 'map_pack_changed' || event.kind == 'resync') {
      unawaited(load());
      return;
    }
    final data = event.data;
    if (!event.kind.startsWith('job_') || data is! Map<String, dynamic>) {
      return;
    }
    final job = Job.fromJson(data);
    if (job.kind != JobKinds.mapPackInstall) return;
    if (job.status == JobStatus.pending || job.status == JobStatus.running) {
      _jobId = job.id;
      _installProgress = job.progress;
      notifyListeners();
      return;
    }
    if (job.id != _jobId) return;
    _jobId = null;
    _installProgress = null;
    _justQueued = false;
    if (job.status == JobStatus.failed) {
      // Nothing on the Quark changed, so there is nothing to load again.
      _error = Exception('map pack install job ${job.id} failed');
      _errorAction = 'download the map';
      notifyListeners();
      return;
    }
    notifyListeners();
    unawaited(load());
  }

  bool _current(int generation) => !isDisposed && generation == _generation;

  @override
  void dispose() {
    _events?.cancel();
    super.dispose();
  }
}
