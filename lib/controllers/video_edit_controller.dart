import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/jobs_controller.dart';
import 'package:quark/models/job.dart';
import 'package:quark/models/video_edit_state.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Loads a video's saved edit state — [FilesService.getVideoEdit].
typedef LoadVideoEditFn =
    Future<VideoEditState> Function(String relPath, {String? serial});

/// Queues a video edit job — [FilesService.editVideo] — and returns its job id.
typedef EditVideoFn =
    Future<int> Function(
      String relPath, {
      String? serial,
      required String mode,
      int rotateDelta,
      VideoPlaybackEdits edits,
      String? destDir,
    });

/// Reverts a video to its original — [FilesService.revertVideoEdit].
typedef RevertVideoEditFn =
    Future<bool> Function(String relPath, {String? serial});

/// Coordinates non-destructive and track-header-baked video editing (rotate,
/// flip, crop, color) for one video in the viewer (#4210).
///
/// Tracks the saved state loaded from the Quark, the active draft while editing,
/// any running `video-edit` job through [JobsController], and Revert to
/// original. When a `replace` save bakes rotation into the file, [onFileChanged]
/// fires so the viewer can reload the video stream.
class VideoEditController extends ChangeNotifier {
  /// Creates a controller talking to [FilesService] unless fakes are provided.
  VideoEditController({
    required this.relPath,
    this.serial,
    LoadVideoEditFn loadVideoEdit = FilesService.getVideoEdit,
    EditVideoFn editVideo = FilesService.editVideo,
    RevertVideoEditFn revertVideoEdit = FilesService.revertVideoEdit,
    JobsController? jobs,
    this.onFileChanged,
  }) : _loadVideoEdit = loadVideoEdit,
       _editVideo = editVideo,
       _revertVideoEdit = revertVideoEdit,
       _jobs = jobs ?? JobsController.instance {
    _jobs.addListener(_onJobsChanged);
  }

  /// Relative path of the video on its drive.
  final String relPath;

  /// Drive serial, or null for built-in storage.
  final String? serial;

  /// Called when a `replace` save finishes with baked rotation changes so the
  /// player reloads the updated file.
  final VoidCallback? onFileChanged;

  final LoadVideoEditFn _loadVideoEdit;
  final EditVideoFn _editVideo;
  final RevertVideoEditFn _revertVideoEdit;
  final JobsController _jobs;

  VideoEditState _saved = VideoEditState.empty;
  bool _isEditing = false;
  VideoEditTool _tool = VideoEditTool.rotate;
  int _pendingRotateDelta = 0;
  VideoPlaybackEdits _draft = VideoPlaybackEdits.none;
  VideoCropAspect _cropAspect = VideoCropAspect.free;
  bool _showOriginal = false;

  bool _starting = false;
  bool _canceling = false;
  bool _reverting = false;
  int? _jobId;
  bool _seen = false;
  bool _disposed = false;

  /// Last state loaded from the Quark.
  VideoEditState get saved => _saved;

  /// Whether the video has a kept original or saved playback instructions.
  bool get hasSavedEdits => _saved.hasEdits;

  /// Whether quarter-turn rotation bakes into this container's display matrix.
  bool get canBakeRotation => _saved.canBakeRotation;

  /// Whether the inline editor controls are open.
  bool get isEditing => _isEditing;

  /// Active tool panel inside the editor.
  VideoEditTool get tool => _tool;

  /// Clockwise degrees added in this edit session (`0`, `90`, `180`, `270`).
  int get pendingRotateDelta => _pendingRotateDelta;

  /// Active crop aspect preset while editing.
  VideoCropAspect get cropAspect => _cropAspect;

  /// Whether the user is peeking at the unedited picture.
  bool get showOriginal => _showOriginal;

  /// Whether a save job is being queued or running.
  bool get isBusy => _starting || _jobId != null;

  /// Whether a cancel request is in flight.
  bool get isCanceling => _canceling;

  /// Whether Revert to original is in flight.
  bool get isReverting => _reverting;

  /// Running job progress in `[0, 1]`, or null while queued.
  double? get progress {
    final id = _jobId;
    final job = id == null ? null : _jobs.jobById(id);
    return job?.status == JobStatus.running ? job!.progress : null;
  }

  /// Edits currently rendered over the video player: draft when editing, saved
  /// playback edits otherwise.
  VideoPlaybackEdits get displayedEdits {
    if (!_isEditing) return _saved.edits;
    return _draft.copyWith(
      rotation: (_saved.edits.rotation + _pendingRotateDelta) % 360,
    );
  }

  /// Whether the draft differs from what is currently saved.
  bool get hasChanges =>
      _pendingRotateDelta != 0 ||
      _draft.flipHorizontal != _saved.edits.flipHorizontal ||
      _draft.flipVertical != _saved.edits.flipVertical ||
      _draft.crop != _saved.edits.crop ||
      _draft.color != _saved.edits.color;

  /// Whether the Rotate & Flip reset button should be enabled.
  bool get canResetRotate =>
      _pendingRotateDelta != 0 ||
      _draft.flipHorizontal ||
      _draft.flipVertical ||
      (!_saved.canBakeRotation && _saved.edits.rotation != 0);

  /// Whether Save as copy would hold at least one edit (rotation, flip, crop,
  /// or color).
  bool get canSaveCopy =>
      _pendingRotateDelta != 0 || !displayedEdits.isIdentity;

  /// Fetches the current edit state from the Quark. Failures are logged and
  /// ignored so playback is never blocked.
  Future<void> load() async {
    try {
      final state = await _loadVideoEdit(relPath, serial: serial);
      if (_disposed) return;
      _saved = state;
      if (!_isEditing) _draft = state.edits;
      _notify();
    } catch (e) {
      debugPrint('[video_edit_controller.dart] Failed to load video edit: $e');
    }
  }

  /// Opens edit mode seeded from the currently saved playback edits.
  void enterEdit() {
    _isEditing = true;
    _tool = VideoEditTool.rotate;
    _pendingRotateDelta = 0;
    _draft = _saved.edits;
    _cropAspect = VideoCropAspect.free;
    _showOriginal = false;
    _notify();
  }

  /// Leaves edit mode and discards any unsaved draft changes.
  void exitEdit() {
    _isEditing = false;
    _pendingRotateDelta = 0;
    _draft = _saved.edits;
    _showOriginal = false;
    _notify();
  }

  /// Switches between Rotate & Flip, Crop, and Color panels.
  void setTool(VideoEditTool next) {
    if (_tool == next) return;
    _tool = next;
    _notify();
  }

  /// Turns the clip 90 degrees counterclockwise.
  void turnLeft() {
    _pendingRotateDelta = (_pendingRotateDelta + 270) % 360;
    _notify();
  }

  /// Turns the clip 90 degrees clockwise.
  void turnRight() {
    _pendingRotateDelta = (_pendingRotateDelta + 90) % 360;
    _notify();
  }

  /// Mirrors the clip left-to-right.
  void toggleFlipHorizontal() {
    _draft = _draft.copyWith(flipHorizontal: !_draft.flipHorizontal);
    _notify();
  }

  /// Mirrors the clip top-to-bottom.
  void toggleFlipVertical() {
    _draft = _draft.copyWith(flipVertical: !_draft.flipVertical);
    _notify();
  }

  /// Resets pending turns and flips back to default orientation.
  void resetRotateAndFlip() {
    _pendingRotateDelta = _saved.canBakeRotation
        ? 0
        : (360 - _saved.edits.rotation % 360) % 360;
    _draft = _draft.copyWith(flipHorizontal: false, flipVertical: false);
    _notify();
  }

  /// Picks a crop aspect preset and snaps the crop box when locked.
  void setCropAspect(
    VideoCropAspect aspect, {
    required double sourceAspectRatio,
  }) {
    _cropAspect = aspect;
    final locked = aspect.resolvedRatio(sourceAspectRatio);
    if (locked != null) {
      _draft = _draft.copyWith(
        crop: VideoCropRect.centeredForAspect(
          targetRatio: locked,
          sourceAspectRatio: sourceAspectRatio,
        ),
      );
    }
    _notify();
  }

  /// Updates the normalized crop rectangle as the user drags.
  void setCrop(VideoCropRect crop) {
    _draft = _draft.copyWith(crop: crop);
    _notify();
  }

  /// Resets the crop rectangle back to the full frame.
  void resetCrop() {
    _cropAspect = VideoCropAspect.free;
    _draft = _draft.copyWith(crop: VideoCropRect.full);
    _notify();
  }

  /// Updates the color adjustment sliders.
  void setColor(VideoColorValues color) {
    _draft = _draft.copyWith(color: color);
    _notify();
  }

  /// Resets all color sliders back to zero.
  void resetColor() {
    _draft = _draft.copyWith(color: VideoColorValues.identity);
    _notify();
  }

  /// Toggles before/after preview.
  void setShowOriginal(bool value) {
    if (_showOriginal == value) return;
    _showOriginal = value;
    _notify();
  }

  /// Queues a `video-edit` job with `mode = copy` or `mode = replace`.
  /// Returns user-facing error copy on refusal, or null when queued.
  Future<String?> save({required bool asCopy}) async {
    if (isBusy) return null;
    _starting = true;
    _notify();
    try {
      _seen = false;
      _jobId = await _editVideo(
        relPath,
        serial: serial,
        mode: asCopy ? 'copy' : 'replace',
        rotateDelta: _pendingRotateDelta,
        edits: _draft.copyWith(rotation: 0),
      );
      _isEditing = false;
      _showOriginal = false;
      _pendingRotateDelta = 0;
    } catch (e) {
      return Errors.videoEdit(e);
    } finally {
      _starting = false;
      _notify();
    }
    unawaited(_jobs.load());
    _onJobsChanged();
    return null;
  }

  /// Cancels the running `video-edit` job. Returns error copy or null.
  Future<String?> cancelJob() async {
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

  /// Reverts the video to its original and clears playback edits.
  Future<({String? error, bool reloadedFile})> revert() async {
    if (_reverting) return (error: null, reloadedFile: false);
    _reverting = true;
    _notify();
    try {
      final revertedFile = await _revertVideoEdit(relPath, serial: serial);
      if (_disposed) return (error: null, reloadedFile: revertedFile);
      _saved = VideoEditState(canBakeRotation: _saved.canBakeRotation);
      _draft = VideoPlaybackEdits.none;
      _pendingRotateDelta = 0;
      _isEditing = false;
      _showOriginal = false;
      return (error: null, reloadedFile: revertedFile);
    } catch (e) {
      return (error: Errors.revertVideoEdit(e), reloadedFile: false);
    } finally {
      _reverting = false;
      _notify();
    }
  }

  void _onJobsChanged() {
    final id = _jobId;
    if (id == null) return;
    final job = _jobs.jobById(id);
    if (job == null && _seen ||
        job?.status == JobStatus.completed ||
        job?.status == JobStatus.failed ||
        job?.status == JobStatus.canceled) {
      final completed = job?.status == JobStatus.completed;
      final isReplace = job?.detail['mode'] == 'replace';
      final bakedRotation = job?.detail['bakedRotation'] == true;
      _jobId = null;
      if (completed && isReplace) {
        unawaited(load());
        if (bakedRotation) {
          onFileChanged?.call();
        }
      }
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
