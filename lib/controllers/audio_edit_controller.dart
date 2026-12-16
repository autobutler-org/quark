import 'package:flutter/foundation.dart';
import 'package:quark/controllers/jobs_controller.dart';
import 'package:quark/controllers/trim_controller.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_path_utils.dart';

/// Looks up the file at a path, throwing when there is none —
/// [FilesService.statFile].
typedef StatFileFn =
    Future<Object?> Function(String filePath, {String? serial});

/// Moves or renames a file — [FilesService.moveFile].
typedef MoveFileFn =
    Future<void> Function(
      String oldPath,
      String newPath, {
      String? oldDeviceSerial,
      String? newDeviceSerial,
    });

/// What a rename did: the file's new path relative to its drive, or the copy
/// saying why it did not happen. Both are null when there was nothing to do.
typedef RenameOutcome = ({String? relPath, String? refusal});

/// Tidies the recording the audio player is playing (#4930): renames it in
/// place, and cuts a clip of it into a new file beside it.
///
/// Rename goes through the file move endpoint, which publishes the move on
/// the event bus as any rename does. The endpoint replaces a file already
/// at the new name, so a name that is taken is refused here first.
///
/// Trim holds the range picked on the trim bar while [trimming], and queues
/// the same trim job the video viewer does: the server copies the audio
/// without decoding it, and the clip lands beside the recording. [trim]
/// follows the job.
class AudioEditController extends ChangeNotifier {
  /// Creates a controller talking to the real services unless overridden.
  AudioEditController({
    TrimVideoFn trimVideo = FilesService.trimVideo,
    JobsController? jobs,
    StatFileFn statFile = FilesService.statFile,
    MoveFileFn moveFile = FilesService.moveFile,
  }) : _statFile = statFile,
       _moveFile = moveFile,
       trim = TrimController(
         trimVideo: trimVideo,
         jobs: jobs,
         refusal: Errors.trimRecording,
       ) {
    trim.addListener(notifyListeners);
  }

  final StatFileFn _statFile;
  final MoveFileFn _moveFile;

  /// The trim job being queued or followed.
  final TrimController trim;

  bool _trimming = false;
  double _trimStart = 0.0;
  double _trimEnd = 1.0;
  bool _renaming = false;
  bool _disposed = false;

  /// Whether the trim bar is showing.
  bool get trimming => _trimming;

  /// Where the clip starts, as a fraction of the recording.
  double get trimStart => _trimStart;

  /// Where the clip ends, as a fraction of the recording.
  double get trimEnd => _trimEnd;

  /// Whether a rename is on its way.
  bool get renaming => _renaming;

  /// Shows the trim bar over the whole recording.
  void startTrimming() => _setTrim(trimming: true);

  /// Hides the trim bar and forgets the range picked.
  void stopTrimming() => _setTrim(trimming: false);

  void _setTrim({required bool trimming}) {
    _trimming = trimming;
    _trimStart = 0.0;
    _trimEnd = 1.0;
    _notify();
  }

  /// Moves the clip's start to [fraction] of the recording.
  void setTrimStart(double fraction) {
    _trimStart = fraction;
    _notify();
  }

  /// Moves the clip's end to [fraction] of the recording.
  void setTrimEnd(double fraction) {
    _trimEnd = fraction;
    _notify();
  }

  /// Queues a clip of [relPath] on [serial], [duration] long, over the range
  /// picked. Returns copy for a refusal, or null when the job was queued,
  /// which hides the trim bar.
  Future<String?> saveTrim({
    required String relPath,
    String? serial,
    required Duration duration,
  }) async {
    if (relPath.isEmpty) return Errors.recordingPathUnknown;
    final totalMs = duration.inMilliseconds;
    if (totalMs <= 0) return Errors.recordingTrimUnavailable;
    final refusal = await trim.start(
      relPath: relPath,
      serial: serial,
      startMs: (_trimStart * totalMs).round(),
      endMs: (_trimEnd * totalMs).round(),
    );
    if (refusal == null) stopTrimming();
    return refusal;
  }

  /// Renames the file at [relPath] on [serial] to [newName] in the same
  /// folder. A name another file has is refused with [Errors.fileNameTaken].
  Future<RenameOutcome> rename({
    required String relPath,
    String? serial,
    required String newName,
  }) async {
    if (relPath.isEmpty) {
      return (relPath: null, refusal: Errors.recordingPathUnknown);
    }
    final oldPath = normalizePath(relPath);
    final newPath = joinPath(parentPath(oldPath), newName);
    if (newPath == oldPath || _renaming) return (relPath: null, refusal: null);
    _renaming = true;
    _notify();
    try {
      if (await _exists(newPath, serial)) {
        return (relPath: null, refusal: Errors.fileNameTaken);
      }
      await _moveFile(
        oldPath,
        newPath,
        oldDeviceSerial: serial,
        newDeviceSerial: serial,
      );
      return (relPath: toRootDir(newPath), refusal: null);
    } catch (e) {
      return (
        relPath: null,
        refusal: Errors.message(e, 'rename the recording'),
      );
    } finally {
      _renaming = false;
      _notify();
    }
  }

  /// Whether a file is at [path] on [serial]. Only a 404 says there is not;
  /// any other failure is thrown, so a rename never goes ahead blind.
  Future<bool> _exists(String path, String? serial) async {
    try {
      await _statFile(path, serial: serial);
      return true;
    } on FilesRequestException catch (e) {
      if (e.statusCode == 404) return false;
      rethrow;
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    trim.removeListener(notifyListeners);
    trim.dispose();
    super.dispose();
  }
}
