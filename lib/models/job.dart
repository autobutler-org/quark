import 'package:flutter/foundation.dart';

/// The [Job.kind] strings the app knows about.
abstract final class JobKinds {
  /// Converting a video to another format.
  static const String videoTranscode = 'video-transcode';

  /// Cutting a clip out of a video into a new file beside it (#3426).
  static const String videoTrim = 'video-trim';

  /// Rotating, flipping, cropping, or color-adjusting a video clip (#4210).
  static const String videoEdit = 'video-edit';

  /// Copying every managed drive onto the snapshot drive.
  static const String snapshotBackup = 'snapshot-backup';

  /// Copying a snapshot drive's files back onto the Quark (#4009).
  static const String snapshotRestore = 'snapshot-restore';

  /// Copying albums, or the whole photo library, into a folder as plain
  /// files with a manifest (#3501).
  static const String photoExport = 'photo-export';

  /// Exporting several photos as new files of a chosen size, format and
  /// metadata (#4209).
  static const String photoFileExport = 'photo-file-export';

  /// Applying a photo edit preset to a selection of photos (#4205).
  static const String photoApplyPreset = 'photo_apply_preset';

  /// Downloading and installing a region's offline map (#4278).
  static const String mapPackInstall = 'map-pack-install';

  /// Importing a Google Takeout export of Google Photos, with its capture
  /// dates and albums (#4446).
  static const String takeoutImport = 'takeout-import';

  /// Copying a Google Drive library onto the Quark as a one-time snapshot
  /// (#3985).
  static const String googleDriveImport = 'google-drive-import';

  /// Copying a camera card's photos and videos onto the Quark (#4186).
  static const String cameraImport = 'camera-import';

  /// Removing the versions a folder's new retention no longer keeps (#4713).
  static const String versionRetention = 'version-retention';

  /// Checking for and staging an automatic or admin-triggered Quark update
  /// (#3113).
  static const String autoUpdate = 'auto-update';

  /// Every kind above, for a listing that shows them all.
  static const List<String> all = [
    videoTranscode,
    videoTrim,
    videoEdit,
    snapshotBackup,
    snapshotRestore,
    photoExport,
    photoFileExport,
    photoApplyPreset,
    mapPackInstall,
    takeoutImport,
    googleDriveImport,
    cameraImport,
    versionRetention,
    autoUpdate,
  ];
}

/// Where a [Job] is in its life.
enum JobStatus {
  pending,
  running,
  completed,
  failed,
  canceled,

  /// A status this build of the app does not know, from a newer Quark.
  unknown,
}

/// A long-running task on the Quark, as `GET /api/v1/jobs` and the `job_*`
/// events describe it.
///
/// The job's `error` field is a server diagnostic and deliberately not read:
/// what a user sees for a failed job comes from `Errors`.
@immutable
class Job {
  const Job({
    required this.id,
    required this.kind,
    required this.name,
    required this.status,
    required this.createdAt,
    this.lane = '',
    this.params = const {},
    this.detail = const {},
    this.progress = 0,
    this.attempts = 0,
    this.startedAt,
    this.finishedAt,
  });

  final int id;

  /// What sort of task this is; see [JobKinds]. A String rather than an enum,
  /// so a kind added on the Quark never breaks parsing here.
  final String kind;

  /// The concurrency lane within [kind] the job runs in. For
  /// [JobKinds.videoTranscode] it is `copy` for a quick stream copy, the only
  /// conversion a Quark runs now; older ones also ran `encode` re-encodes.
  /// Empty for a kind with one lane.
  final String lane;

  /// A short description of the task, written by the Quark in English:
  /// "Convert vacation.mkv to MOV". A view that wants its own translatable
  /// label builds one from [kind] and [params] and falls back to this.
  final String name;

  /// The kind-specific inputs the job was queued with, unmodifiable. For
  /// [JobKinds.videoTranscode] that is `relPath`, `serial`, `format`, and
  /// `quality`.
  /// Empty when the Quark sends none.
  final Map<String, Object?> params;

  /// What the job's handler saved about its run, unmodifiable: a
  /// [JobKinds.videoTrim] that completed holds the clip's `relPath` and its
  /// `actualStartMs`. Empty when there is none.
  final Map<String, Object?> detail;

  final JobStatus status;

  /// From 0 to 1.
  final double progress;

  /// How many times the job has started running: 0 before its first run, one
  /// more each time it runs again after a retry.
  final int attempts;

  final DateTime createdAt;

  /// Null until the job starts running.
  final DateTime? startedAt;

  /// Null until the job completes, fails, or is canceled.
  final DateTime? finishedAt;

  factory Job.fromJson(Map<String, dynamic> json) => Job(
    id: (json['id'] as num?)?.toInt() ?? 0,
    kind: json['kind'] as String? ?? '',
    lane: json['lane'] as String? ?? '',
    name: json['name'] as String? ?? '',
    params: switch (json['params']) {
      final Map<String, dynamic> params => Map<String, Object?>.unmodifiable(
        params,
      ),
      _ => const {},
    },
    detail: switch (json['detail']) {
      final Map<String, dynamic> detail => Map<String, Object?>.unmodifiable(
        detail,
      ),
      _ => const {},
    },
    status: JobStatus.values.asNameMap()[json['status']] ?? JobStatus.unknown,
    progress: (json['progress'] as num?)?.toDouble() ?? 0,
    attempts: (json['attempts'] as num?)?.toInt() ?? 0,
    createdAt:
        _parseTime(json['createdAt']) ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    startedAt: _parseTime(json['startedAt']),
    finishedAt: _parseTime(json['finishedAt']),
  );
}

DateTime? _parseTime(Object? value) =>
    value is String ? DateTime.tryParse(value) : null;
