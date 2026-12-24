import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/models/job.dart';
import 'package:quark/models/trim_result.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/jobs_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// What to tell the user when a job finishes: a sentence, and optionally an
/// action that opens [route].
@immutable
class JobAnnouncement {
  /// Creates an announcement.
  const JobAnnouncement(this.message, {this.actionLabel, this.route});

  /// The snack bar's text.
  final String message;

  /// The action's label, or null for no action.
  final String? actionLabel;

  /// Where the action goes. Null exactly when [actionLabel] is.
  final String? route;
}

/// The jobs on the Quark, for the whole app session.
///
/// One instance, [instance], feeds Settings' Jobs section and the finish announcements,
/// so both read the same list and a single events subscription. The list is
/// fetched again on every terminal `job_*` event rather than trusted to the
/// event stream, which drops events when a subscriber lags.
///
/// Service calls arrive as function parameters defaulting to the real static
/// methods, so a test passes fakes without a mocking library.
class JobsController extends ChangeNotifier {
  /// Creates a controller talking to the real services unless overridden.
  JobsController({
    Future<List<Job>> Function({required List<String> kinds}) listJobs =
        JobsService.listJobs,
    Future<Job> Function(int id) cancelJob = JobsService.cancelJob,
    Future<void> Function(int id) retryJob = JobsService.retryJob,
    Stream<FileEvent> Function() events = _appEvents,
    ValueListenable<String?> Function() session = _appSession,
    DateTime Function() clock = DateTime.now,
  }) : _listJobs = listJobs,
       _cancelJob = cancelJob,
       _retryJob = retryJob,
       _events = events,
       _session = session,
       _clock = clock;

  /// The app's one controller.
  static final JobsController instance = JobsController();

  final Future<List<Job>> Function({required List<String> kinds}) _listJobs;
  final Future<Job> Function(int id) _cancelJob;
  final Future<void> Function(int id) _retryJob;
  final Stream<FileEvent> Function() _events;
  final ValueListenable<String?> Function() _session;
  final DateTime Function() _clock;

  final _announcements = StreamController<JobAnnouncement>.broadcast();
  StreamSubscription<FileEvent>? _subscription;
  ValueListenable<String?>? _sessionToken;
  Timer? _ticker;
  int _generation = 0;

  List<Job> _jobs = const [];
  bool _isLoading = false;
  String? _error;

  /// Whether a fetch is in flight.
  bool get isLoading => _isLoading;

  /// Copy for the last failed fetch, or null.
  String? get error => _error;

  /// The job with [id], or null when the list does not hold it (yet).
  Job? jobById(int id) {
    for (final job in _jobs) {
      if (job.id == id) return job;
    }
    return null;
  }

  /// How many jobs are running now.
  int get runningCount =>
      _jobs.where((j) => j.status == JobStatus.running).length;

  /// Every job of a kind in [JobKinds], newest first, as the package's list
  /// renders them, with elapsed time as of now.
  List<JobItem> get items => [
    for (final job in _jobs)
      JobItem(
        id: job.id,
        name: job.name,
        status: switch (job.status) {
          JobStatus.pending => JobItemStatus.pending,
          JobStatus.running => JobItemStatus.running,
          JobStatus.completed => JobItemStatus.completed,
          JobStatus.failed => JobItemStatus.failed,
          JobStatus.canceled => JobItemStatus.canceled,
          JobStatus.unknown => JobItemStatus.unknown,
        },
        progress: job.progress,
        attempts: job.attempts,
        elapsed: switch (job.startedAt) {
          null => null,
          final started => (job.finishedAt ?? _clock()).difference(started),
        },
        isQuickCopy: job.lane == 'copy',
        canCancel:
            job.status == JobStatus.pending || job.status == JobStatus.running,
        canRetry:
            job.status == JobStatus.failed &&
            job.kind != JobKinds.photoApplyPreset,
      ),
  ];

  /// What to say when a job completes or fails, on whatever page is open.
  Stream<JobAnnouncement> get announcements => _announcements.stream;

  /// Subscribes to the events stream and the session, loading whenever a user
  /// is signed in so [runningCount] is right before the Jobs tab is opened.
  /// Safe to call more than once.
  void start() {
    if (_subscription != null) return;
    _subscription = _events().listen(_onEvent);
    final session = _sessionToken = _session()..addListener(_onSessionChanged);
    if (session.value != null) unawaited(load());
  }

  /// Signing in (or in as someone else) loads that user's jobs; signing out
  /// forgets them, so the badge never shows another session's count.
  void _onSessionChanged() {
    if (_sessionToken?.value != null) {
      unawaited(load());
      return;
    }
    _generation++;
    _jobs = const [];
    _error = null;
    _isLoading = false;
    _syncTicker();
    notifyListeners();
  }

  /// Fetches the list. Never throws: a failure lands in [error].
  Future<void> load() async {
    final generation = ++_generation;
    _isLoading = true;
    notifyListeners();
    try {
      final jobs = await _listJobs(kinds: JobKinds.all);
      if (generation != _generation) return;
      _jobs = jobs;
      _error = null;
    } catch (e) {
      if (generation != _generation) return;
      debugPrint('[jobs_controller.dart] Failed to list jobs: $e');
      _error = Errors.message(e, 'load your jobs');
    }
    _isLoading = false;
    _syncTicker();
    notifyListeners();
  }

  /// Cancels job [id]. Returns copy for a refusal, or null when it worked.
  Future<String?> cancel(int id) async {
    try {
      _apply(await _cancelJob(id));
      notifyListeners();
      return null;
    } catch (e) {
      return Errors.cancelJob(e);
    }
  }

  /// Retries failed job [id]. Returns copy for a refusal, or null when it
  /// worked.
  Future<String?> retry(int id) async {
    try {
      await _retryJob(id);
    } catch (e) {
      return Errors.retryJob(e);
    }
    await load();
    return null;
  }

  /// The announcement for [job] finishing, or null when it has not completed
  /// or failed. A completed trim says where its clip starts when that is not
  /// where it was asked to (#3426).
  static JobAnnouncement? announcementFor(Job job) {
    final relPath = job.params['relPath'];
    final source = relPath is String && relPath.isNotEmpty ? relPath : null;
    final name = source?.split('/').last;
    final format = job.params['format'];
    // What the job was doing, as Errors.jobFailed words it, and the sentence
    // for it done; null for a kind the app has no words for.
    final (String? action, String? done) = switch (job.kind) {
      JobKinds.videoTranscode when format is String && format.isNotEmpty =>
        name == null
            ? (null, null)
            : (
                'convert $name to ${format.toUpperCase()}',
                'Converted $name to ${format.toUpperCase()}',
              ),
      JobKinds.videoTrim when name != null => (
        'trim $name',
        TrimResult.fromJob(job)?.savedMessage ?? 'Trimmed $name',
      ),
      JobKinds.videoEdit when name != null => (
        'save edits to $name',
        job.params['mode'] == 'copy'
            ? 'Saved edited copy of $name'
            : 'Saved edits to $name',
      ),
      _ => (null, null),
    };

    switch (job.status) {
      case JobStatus.completed:
        if (done == null) return JobAnnouncement(job.name);
        final serial = job.params['serial'];
        return JobAnnouncement(
          done,
          actionLabel: 'Show',
          // The output lands beside the source.
          route: AppRoutes.containingFolder(
            source!,
            serial: serial is String ? serial : '',
          ),
        );
      case JobStatus.failed:
        return JobAnnouncement(
          Errors.jobFailed(action: action, name: job.name),
          actionLabel: 'View',
          route: AppRoutes.settingsTab(SettingsTab.jobs),
        );
      default:
        return null;
    }
  }

  void _onEvent(FileEvent event) {
    // The Quark shows an account only the jobs it queued on files it can
    // still read, so a sharing change or an account change can add or remove
    // jobs without any job event. A resync means the socket dropped events,
    // job events among them (#2763).
    if (const {
      'access_changed',
      'account_changed',
      'resync',
    }.contains(event.kind)) {
      unawaited(load());
      return;
    }
    final data = event.data;
    if (!event.kind.startsWith('job_') || data is! Map<String, dynamic>) {
      return;
    }
    final job = Job.fromJson(data);
    if (JobKinds.all.contains(job.kind)) {
      _apply(job);
      notifyListeners();
    }
    final announcement = announcementFor(job);
    if (announcement != null) _announcements.add(announcement);
    if (job.status == JobStatus.completed ||
        job.status == JobStatus.failed ||
        job.status == JobStatus.canceled) {
      unawaited(load());
    }
  }

  /// Replaces the job with [job]'s id, or puts [job] first as the newest.
  void _apply(Job job) {
    final index = _jobs.indexWhere((j) => j.id == job.id);
    _jobs = index < 0
        ? [job, ..._jobs]
        : [..._jobs.take(index), job, ..._jobs.skip(index + 1)];
    _syncTicker();
  }

  /// Ticks once a second while anything runs, so elapsed time stays live.
  void _syncTicker() {
    if (runningCount == 0) {
      _ticker?.cancel();
      _ticker = null;
    } else {
      _ticker ??= Timer.periodic(
        const Duration(seconds: 1),
        (_) => notifyListeners(),
      );
    }
  }

  @override
  void dispose() {
    _generation++;
    _subscription?.cancel();
    _sessionToken?.removeListener(_onSessionChanged);
    _ticker?.cancel();
    _announcements.close();
    super.dispose();
  }

  static ValueListenable<String?> _appSession() =>
      AppSettings.instance.sessionTokenNotifier;

  static Stream<FileEvent> _appEvents() {
    EventsService.instance.start();
    return EventsService.instance.events;
  }
}
