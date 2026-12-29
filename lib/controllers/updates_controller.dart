import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/restart_controller.dart';
import 'package:quark/models/job.dart';
import 'package:quark/models/update_status.dart';
import 'package:quark/pages/settings_page.dart' show releaseNotesUrl;
import 'package:quark/services/events_service.dart';
import 'package:quark/services/jobs_service.dart';
import 'package:quark/services/updates_service.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/local_time_zone.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// State and actions for the Settings > Maintenance > Updates screen (#3113).
///
/// Loads automatic update status and recent `auto-update` job history, follows
/// admin SSE/WebSocket events so changes appear live, and exposes plain-language
/// copy and package model types so `UpdatesPage` stays a thin composition.
///
/// Every service call is injected as a function parameter defaulting to the
/// real static method, so controller tests pass fakes without a mocking
/// library.
class UpdatesController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller wired to the real services unless overridden.
  UpdatesController({
    Future<UpdateStatus> Function() getStatus = UpdatesService.getStatus,
    Future<UpdateStatus> Function({
          required bool enabled,
          int? quietHour,
          String? timeZone,
        })
        updateSettings =
        UpdatesService.updateSettings,
    Future<int> Function() triggerCheck = UpdatesService.triggerCheck,
    RestartController? restart,
    Future<List<Job>> Function({required List<String> kinds}) listJobs =
        JobsService.listJobs,
    Future<Job> Function(int id) cancelJob = JobsService.cancelJob,
    Stream<FileEvent> Function() events = _appEvents,
    Future<String> Function() timeZone = householdTimeZone,
  }) : _getStatus = getStatus,
       _updateSettings = updateSettings,
       _triggerCheck = triggerCheck,
       restart = restart ?? RestartController(),
       _listJobs = listJobs,
       _cancelJob = cancelJob,
       _events = events,
       _timeZone = timeZone {
    this.restart.addListener(notifyListeners);
  }

  final Future<UpdateStatus> Function() _getStatus;
  final Future<UpdateStatus> Function({
    required bool enabled,
    int? quietHour,
    String? timeZone,
  })
  _updateSettings;
  final Future<int> Function() _triggerCheck;
  final Future<List<Job>> Function({required List<String> kinds}) _listJobs;
  final Future<Job> Function(int id) _cancelJob;
  final Stream<FileEvent> Function() _events;
  final Future<String> Function() _timeZone;

  /// The restart shared with Settings > Maintenance (#5930). Owned and
  /// disposed here.
  final RestartController restart;

  static Stream<FileEvent> _appEvents() => EventsService.instance.events;

  StreamSubscription<FileEvent>? _subscription;
  int _loadGeneration = 0;

  UpdateStatus? _status;
  List<Job> _jobs = const [];
  bool _isLoading = false;
  bool _isSaving = false;
  bool _isTriggering = false;
  bool _isDeferring = false;
  bool _disconnected = false;
  String? _loadError;
  String? _statusActionError;
  String? _settingsError;

  /// The last status snapshot from the Quark, or null before the first load.
  UpdateStatus? get status => _status;

  /// Recent `auto-update` jobs, newest first.
  List<Job> get jobs => _jobs;

  /// Whether a status refresh is currently in flight.
  bool get isLoading => _isLoading;

  /// True only while waiting for the very first load with no data yet.
  bool get isInitialLoading =>
      _isLoading && _status == null && _loadError == null;

  /// Whether a settings save is currently in flight.
  bool get isSaving => _isSaving;

  /// Whether a manual check request is currently in flight.
  bool get isTriggering => _isTriggering;

  /// Whether postponing an in-flight update check is currently in flight.
  bool get isDeferring => _isDeferring;

  /// Whether the device is restarting to finish an update.
  bool get isRestartingDevice => restart.isBusy;

  /// Whether any mutation (save, check, postpone, or device restart) is
  /// currently running.
  bool get isWorking =>
      _isSaving || _isTriggering || _isDeferring || isRestartingDevice;

  /// Whether the last load failed because the Quark could not be reached.
  bool get isDisconnected => _disconnected;

  /// Plain-language error from the last status load, or null.
  String? get loadError => _loadError;

  /// Plain-language error from the last check, postpone or restart, or null.
  String? get statusActionError => _statusActionError;

  /// Plain-language error from the last schedule setting save, or null.
  String? get settingsError => _settingsError;

  /// Whether automatic updates can be managed on this device.
  bool get isAvailable => _status?.available ?? false;

  /// Whether automatic updates are turned on.
  bool get enabled => _status?.enabled ?? false;

  /// Whether this Quark restarts the device by itself to finish an update.
  bool get _restartsItself => _status?.timeZone != null;

  /// Whether automatic updates run in UTC because no time zone was ever stored
  /// (#5931), so the page offers to use the admin's own.
  bool get needsTimeZone => enabled && _status?.timeZone == '';

  bool get _runsInUtc => needsTimeZone || _status?.timeZone == 'UTC';

  /// What [useLocalTime] offers, or null when a time zone is stored.
  String? get timeZoneNote => needsTimeZone
      ? 'This hour is in UTC, not your own time. Quark can use '
            '${formatHour(quietHour)} where you are instead.'
      : null;

  /// The saved quiet hour (0–23), defaulting to 3:00 AM.
  int get quietHour => _status?.quietHour ?? UpdateStatus.defaultQuietHour;

  /// The currently pending or running `auto-update` job, if any.
  Job? get activeJob {
    for (final job in _jobs) {
      if (job.status == JobStatus.running || job.status == JobStatus.pending) {
        return job;
      }
    }
    return null;
  }

  /// Whether an update check or download is currently in progress.
  bool get isUpdateInFlight =>
      _status?.state == UpdatePhase.checking || activeJob != null;

  /// Whether the admin can start a manual update check right now.
  bool get canCheckNow => isAvailable && !isWorking && !isUpdateInFlight;

  /// Whether an active update check or wait can be postponed right now.
  bool get canDeferActive => activeJob != null && !_isDeferring && !_isSaving;

  /// Whether a downloaded update is waiting for the device to restart.
  bool get canRestartDevice =>
      isAvailable && _status?.state == UpdatePhase.staged && !isWorking;

  /// Visual state for `QuarkUpdatesStatusCard`.
  QuarkUpdateState get visualState {
    if (isRestartingDevice) return QuarkUpdateState.installing;
    final s = _status;
    if (s == null) return QuarkUpdateState.idle;
    if (!s.available) return QuarkUpdateState.unavailable;
    return switch (s.state) {
      UpdatePhase.upToDate => QuarkUpdateState.upToDate,
      UpdatePhase.staged => QuarkUpdateState.updateReady,
      UpdatePhase.checking => QuarkUpdateState.installing,
      UpdatePhase.deferred => QuarkUpdateState.deferred,
      UpdatePhase.rolledBack => QuarkUpdateState.rolledBack,
      UpdatePhase.failed => QuarkUpdateState.failed,
      UpdatePhase.unavailable => QuarkUpdateState.unavailable,
      UpdatePhase.idle || UpdatePhase.unknown => QuarkUpdateState.idle,
    };
  }

  /// Plain-language status headline for `QuarkUpdatesStatusCard`.
  String get statusHeadline {
    if (isRestartingDevice) {
      return restart.restartsDevice ? 'Restarting the device' : 'Restarting';
    }
    final s = _status;
    if (s == null) return 'Checking status';
    if (!s.available) return 'Managed outside Quark';
    return switch (s.state) {
      UpdatePhase.upToDate => 'Up to date',
      UpdatePhase.staged => 'Update ready',
      UpdatePhase.checking => 'Installing update',
      UpdatePhase.deferred => 'Waiting for a quiet time',
      UpdatePhase.rolledBack => 'Returned to previous version',
      UpdatePhase.failed => 'Update paused',
      UpdatePhase.unavailable => 'Managed outside Quark',
      UpdatePhase.idle || UpdatePhase.unknown =>
        s.enabled ? 'Automatic updates are on' : 'Automatic updates are off',
    };
  }

  /// Plain-language summary describing what Quark is doing or did last.
  String get statusMessage {
    if (isRestartingDevice) {
      return restart.restartsDevice
          ? 'The update is finishing. This can take a few minutes, and this '
                'page updates by itself when the device is back.'
          : 'Quark is away for a few seconds. This page updates by itself when '
                'it is back.';
    }
    final s = _status;
    if (s == null) return '';
    if (!s.available) {
      return s.message.isNotEmpty
          ? s.message
          : Errors.updatesUnavailable(s.reason);
    }
    if (s.state == UpdatePhase.idle && s.enabled) {
      return scheduleSummary;
    }
    if (s.message.isNotEmpty) return s.message;
    return switch (s.state) {
      UpdatePhase.upToDate => 'Quark is up to date.',
      UpdatePhase.staged =>
        'A new update is ready and will finish installing when the device '
            'restarts.',
      UpdatePhase.checking => 'Checking for and preparing updates.',
      UpdatePhase.deferred =>
        'Quark is waiting for uploads and other tasks to finish before '
            'updating.',
      UpdatePhase.rolledBack =>
        "The last update didn't start properly, so Quark went back to the "
            'previous version and kept your files safe.',
      UpdatePhase.failed =>
        "Couldn't install the update right now. Your files are safe, and Quark "
            'will try again later.',
      UpdatePhase.unavailable => Errors.updatesUnavailable(s.reason),
      UpdatePhase.idle || UpdatePhase.unknown => scheduleSummary,
    };
  }

  /// Extra plain-language note shown when a prior update rolled back, even if
  /// the current phase has moved on (for example while checking again).
  String? get rollbackNote {
    final s = _status;
    if (s == null || !s.rolledBack || s.state == UpdatePhase.rolledBack) {
      return null;
    }
    return "A previous update didn't start properly, so Quark went back to the "
        'working version and kept your files safe. That update will be '
        'skipped until a newer release is ready.';
  }

  /// Plain-language explanation shown when automatic updates are unavailable.
  String? get unavailableMessage {
    final s = _status;
    if (s == null || s.available) return null;
    return Errors.updatesUnavailable(s.reason);
  }

  /// Current installed version label formatted for display.
  String get installedVersionLabel {
    final raw = _status?.installedVersion.trim() ?? '';
    if (raw.isEmpty || raw == 'NOSEMVER') return 'Development build';
    return raw.startsWith('v') ? raw : 'v$raw';
  }

  /// Available (staged) version label, or null when none is waiting.
  String? get availableVersionLabel {
    final raw = _status?.stagedVersion?.trim() ?? '';
    if (raw.isEmpty) return null;
    return raw.startsWith('v') ? raw : 'v$raw';
  }

  /// Release notes link for the installed version, or null for a dev build.
  String? get installedReleaseUrl {
    final raw = _status?.installedVersion ?? '';
    return releaseNotesUrl(raw);
  }

  /// Release notes link for the staged version, or null.
  String? get availableReleaseUrl {
    final raw = _status?.stagedVersion ?? '';
    return releaseNotesUrl(raw);
  }

  /// Readable summary of when Quark last checked for updates, or null.
  String? get lastCheckedLabel {
    final at = _status?.lastCheckedAt;
    if (at == null) return null;
    return 'Last checked: ${formatTimestamp(at)}';
  }

  /// Readable summary of when Quark will try again after a failure, or null.
  String? get nextRetryLabel {
    final at = _status?.nextRetryAt;
    if (at == null) return null;
    return 'Next automatic try: ${formatTimestamp(at)}';
  }

  /// Plain-language description of the current automatic update schedule.
  String get scheduleSummary {
    final clock = '${formatHour(quietHour)}${_runsInUtc ? ' UTC' : ''}';
    if (!enabled) {
      return _restartsItself
          ? 'Turn this on so Quark keeps itself up to date. It will restart '
                'the device around $clock to finish an update, and be away for '
                'a few minutes.'
          : 'Turn this on so Quark keeps itself up to date while you sleep.';
    }
    if (_runsInUtc) {
      return 'Quark will install updates around $clock, once uploads and '
          'backups are done. It restarts the device to finish an update, and '
          'is away for a few minutes.';
    }
    final partOfDay = describePartOfDay(quietHour);
    return _restartsItself
        ? 'Quark will install updates $partOfDay around $clock, once uploads '
              'and backups are done. It restarts the device to finish an '
              'update, and is away for a few minutes.'
        : 'Quark will install updates $partOfDay around $clock, only when '
              'nobody is uploading or backing up.';
  }

  /// All 24 quiet-hour choices for `QuarkAutoUpdateSettingsCard`.
  /// They name UTC while that is what the hour is in.
  List<QuarkQuietHourOption> get quietHourOptions => [
    for (var hour = 0; hour < 24; hour++)
      QuarkQuietHourOption(
        hour: hour,
        label: _runsInUtc ? '${formatHour(hour)} UTC' : formatHourOption(hour),
      ),
  ];

  /// Recent update jobs mapped into immutable package items.
  List<QuarkUpdateActivityItem> get activityItems => [
    for (final job in _jobs) _toActivityItem(job),
  ];

  /// Subscribes to live admin update events. Safe to call more than once.
  void startListening() {
    if (_subscription != null) return;
    _subscription = _events().listen(_onEvent);
  }

  /// Fetches update status and recent `auto-update` jobs. Never throws. Does
  /// nothing while the device restarts, when failing to answer is expected.
  Future<void> load() async {
    if (isRestartingDevice) return;
    final generation = ++_loadGeneration;
    _isLoading = true;
    notifyListeners();

    try {
      final status = await _getStatus();
      if (isDisposed || generation != _loadGeneration) return;
      _status = status;
      _loadError = null;
      _disconnected = false;
    } catch (e) {
      if (isDisposed || generation != _loadGeneration) return;
      debugPrint('[updates_controller.dart] Failed to load status: $e');
      _loadError = Errors.message(e, 'load update status');
      _disconnected = isQuarkUnreachableError(e);
      _isLoading = false;
      notifyListeners();
      return;
    }

    try {
      final jobs = await _listJobs(kinds: const [JobKinds.autoUpdate]);
      if (isDisposed || generation != _loadGeneration) return;
      _jobs = jobs;
    } catch (e) {
      // Keep status visible even if job history temporarily fails to load.
      debugPrint('[updates_controller.dart] Failed to load update jobs: $e');
    }

    if (isDisposed || generation != _loadGeneration) return;
    _isLoading = false;
    notifyListeners();
  }

  /// Turns automatic updates on or off, keeping the saved quiet hour. Turning
  /// them on puts that hour in the admin's time zone.
  Future<void> setEnabled(bool value) => _save(
    enabled: value,
    quietHour: quietHour,
    withTimeZone: value,
    action: 'save your update settings',
  );

  /// Saves the preferred quiet hour (0–23), in the admin's time zone.
  Future<void> setQuietHour(int hour) => _save(
    enabled: enabled,
    quietHour: hour,
    withTimeZone: true,
    action: 'save the quiet time',
  );

  /// Keeps the saved hour but puts it in the admin's time zone, for a setting
  /// that has none.
  Future<void> useLocalTime() => setQuietHour(quietHour);

  Future<void> _save({
    required bool enabled,
    required int quietHour,
    required bool withTimeZone,
    required String action,
  }) async {
    if (_isSaving || !isAvailable) return;
    _isSaving = true;
    _settingsError = null;
    notifyListeners();
    try {
      _status = await _updateSettings(
        enabled: enabled,
        quietHour: quietHour,
        timeZone: withTimeZone ? await _timeZone() : null,
      );
    } catch (e) {
      debugPrint('[updates_controller.dart] Failed to $action: $e');
      _settingsError = Errors.message(e, action);
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }

  /// Starts an update check now through the same path as scheduled updates.
  Future<void> checkNow() async {
    if (!canCheckNow) return;
    _isTriggering = true;
    _statusActionError = null;
    notifyListeners();
    var started = false;
    try {
      await _triggerCheck();
      started = true;
    } catch (e) {
      debugPrint('[updates_controller.dart] Failed to trigger check: $e');
      _statusActionError = Errors.message(e, 'check for updates');
    } finally {
      _isTriggering = false;
      notifyListeners();
    }
    if (started && !isDisposed) {
      await load();
    }
  }

  /// Postpones the currently queued or running update check by canceling its
  /// job.
  Future<void> deferActiveUpdate() async {
    final job = activeJob;
    if (job == null || _isDeferring) return;
    _isDeferring = true;
    _statusActionError = null;
    notifyListeners();
    var canceled = false;
    try {
      await _cancelJob(job.id);
      canceled = true;
    } catch (e) {
      debugPrint('[updates_controller.dart] Failed to postpone update: $e');
      _statusActionError = Errors.message(e, 'postpone the update');
    } finally {
      _isDeferring = false;
      notifyListeners();
    }
    if (canceled && !isDisposed) {
      await load();
    }
  }

  /// Restarts the device so a staged update finishes, waits it out, and loads
  /// how the update ended.
  Future<void> restartDevice() async {
    if (!canRestartDevice) return;
    _loadGeneration++;
    _isLoading = false;
    _statusActionError = null;
    await restart.restart();
    if (isDisposed) return;
    _statusActionError = restart.error;
    await load();
  }

  void _onEvent(FileEvent event) {
    if (event.kind == 'auto_update_settings_changed' ||
        event.kind == 'auto_update_status_changed' ||
        event.kind == 'resync') {
      unawaited(load());
      return;
    }
    if (event.kind.startsWith('job_')) {
      final data = event.data;
      if (data is Map && data['kind'] == JobKinds.autoUpdate) {
        unawaited(load());
      }
    }
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    _subscription = null;
    restart.dispose();
    super.dispose();
  }

  /// Plain-language part of day for [hour] (0–23).
  static String describePartOfDay(int hour) {
    if (hour >= 22 || hour <= 5) return 'overnight';
    if (hour < 12) return 'in the morning';
    if (hour < 17) return 'in the afternoon';
    return 'in the evening';
  }

  /// Formats [hour] (0–23) in plain 12-hour clock text, such as `"3:00 AM"`.
  static String formatHour(int hour) {
    final normalized = hour.clamp(0, 23);
    if (normalized == 0) return '12:00 AM';
    if (normalized < 12) return '$normalized:00 AM';
    if (normalized == 12) return '12:00 PM';
    return '${normalized - 12}:00 PM';
  }

  /// Formats [hour] (0–23) for the quiet-time dropdown, annotating Midnight,
  /// the recommended 3:00 AM default, and Noon.
  static String formatHourOption(int hour) {
    final base = formatHour(hour);
    return switch (hour) {
      0 => '$base (Midnight)',
      UpdateStatus.defaultQuietHour => '$base (Recommended)',
      12 => '$base (Noon)',
      _ => base,
    };
  }

  /// Formats [timestamp] in readable local date and 12-hour time without raw
  /// ISO strings, such as `"Dec 18, 2026 at 3:00 AM"`.
  static String formatTimestamp(DateTime timestamp) {
    final local = timestamp.toLocal();
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final month = months[local.month - 1];
    final hour12 = local.hour == 0
        ? 12
        : local.hour > 12
        ? local.hour - 12
        : local.hour;
    final period = local.hour < 12 ? 'AM' : 'PM';
    final minute = local.minute.toString().padLeft(2, '0');
    return '$month ${local.day}, ${local.year} at $hour12:$minute $period';
  }

  static QuarkUpdateActivityItem _toActivityItem(Job job) {
    final trigger = job.params['trigger'];
    final title = trigger == 'manual'
        ? 'Manual update check'
        : 'Automatic update check';
    final detailState = job.detail['state'] as String?;
    final detailMsg = (job.detail['message'] as String?)?.trim();
    final (statusLabel, state) = switch (job.status) {
      JobStatus.pending => ('Waiting to start', QuarkUpdateState.deferred),
      JobStatus.running =>
        detailState == 'deferred'
            ? ('Waiting for quiet time', QuarkUpdateState.deferred)
            : ('In progress', QuarkUpdateState.installing),
      JobStatus.completed => switch (detailState) {
        'staged' => ('Update ready', QuarkUpdateState.updateReady),
        'deferred' => ('Deferred', QuarkUpdateState.deferred),
        'rolled_back' => (
          'Returned to previous version',
          QuarkUpdateState.rolledBack,
        ),
        _ => ('Up to date', QuarkUpdateState.upToDate),
      },
      JobStatus.failed => ("Couldn't finish", QuarkUpdateState.failed),
      JobStatus.canceled => ('Postponed', QuarkUpdateState.idle),
      JobStatus.unknown => ('Update check', QuarkUpdateState.idle),
    };
    final timestamp = job.finishedAt ?? job.startedAt ?? job.createdAt;
    return QuarkUpdateActivityItem(
      id: job.id,
      title: title,
      statusLabel: statusLabel,
      state: state,
      timestampLabel: formatTimestamp(timestamp),
      detail: detailMsg != null && detailMsg.isNotEmpty ? detailMsg : null,
    );
  }
}
