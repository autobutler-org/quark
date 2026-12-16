import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/jobs_controller.dart';
import 'package:quark/models/job.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/error_text.dart';

/// Queues a trim of a video or an audio recording — [FilesService.trimVideo]
/// — and returns its job's id.
typedef TrimVideoFn =
    Future<int> Function(
      String relPath, {
      String? serial,
      required int startMs,
      required int endMs,
    });

/// One clip being saved from the video viewer (#3426) or the audio player
/// (#4930): queues the trim job, follows its progress, and cancels it.
///
/// The job is read from [JobsController], which already follows every job
/// through the `job_*` events and fetches the list again when they are
/// dropped, so this keeps no subscription of its own. When the job ends, [isBusy] goes false;
/// the saved or failed toast is [JobsController.announcementFor]'s, shown on
/// whatever page is open, since the clip goes on saving if the viewer closes.
class TrimController extends ChangeNotifier {
  /// Creates a controller talking to the real services unless overridden.
  ///
  /// [refusal] turns a failed queueing into copy: [Errors.trim] for a video,
  /// [Errors.trimRecording] for the audio player's recording (#4930).
  TrimController({
    TrimVideoFn trimVideo = FilesService.trimVideo,
    JobsController? jobs,
    String Function(Object? error) refusal = Errors.trim,
  }) : _trimVideo = trimVideo,
       _refusal = refusal,
       _jobs = jobs ?? JobsController.instance {
    _jobs.addListener(_onJobsChanged);
  }

  final TrimVideoFn _trimVideo;
  final String Function(Object? error) _refusal;
  final JobsController _jobs;

  bool _starting = false;
  bool _canceling = false;
  int? _jobId;
  // Whether the list has held the job, so its leaving the list later (pruned,
  // or no longer visible to this account) ends it too.
  bool _seen = false;
  bool _disposed = false;

  /// Whether a trim is being queued or its job has not ended.
  bool get isBusy => _starting || _jobId != null;

  /// Whether a cancel has been asked for and the job has not ended yet.
  bool get isCanceling => _canceling;

  /// How far the job has got, from 0 to 1, or null while it is being queued
  /// or waits for its turn.
  double? get progress {
    final id = _jobId;
    final job = id == null ? null : _jobs.jobById(id);
    return job?.status == JobStatus.running ? job!.progress : null;
  }

  /// Queues a trim of [relPath] on [serial] from [startMs] to [endMs].
  /// Returns copy for a refusal, or null when the job was queued. Does nothing
  /// while a trim is already [isBusy].
  Future<String?> start({
    required String relPath,
    String? serial,
    required int startMs,
    required int endMs,
  }) async {
    if (isBusy) return null;
    _starting = true;
    _notify();
    try {
      _seen = false;
      _jobId = await _trimVideo(
        relPath,
        serial: serial,
        startMs: startMs,
        endMs: endMs,
      );
    } catch (e) {
      return _refusal(e);
    } finally {
      _starting = false;
      _notify();
    }
    // A short trim can end before its job_queued event is read, and the
    // list holds only what the events and the last fetch put there.
    unawaited(_jobs.load());
    _onJobsChanged();
    return null;
  }

  /// Cancels the trim's job. Returns copy for a refusal, or null when it
  /// worked or there is nothing to cancel.
  Future<String?> cancel() async {
    final id = _jobId;
    if (id == null || _canceling) return null;
    _canceling = true;
    _notify();
    final refusal = await _jobs.cancel(id);
    _canceling = false;
    _onJobsChanged();
    _notify();
    return refusal;
  }

  /// Lets go of the job once the list shows it ended, or drops it after
  /// having held it.
  void _onJobsChanged() {
    final id = _jobId;
    if (id == null) return;
    final job = _jobs.jobById(id);
    if (job == null && _seen ||
        job?.status == JobStatus.completed ||
        job?.status == JobStatus.failed ||
        job?.status == JobStatus.canceled) {
      _jobId = null;
    }
    _seen |= job != null;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _jobs.removeListener(_onJobsChanged);
    super.dispose();
  }
}
