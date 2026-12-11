import 'package:flutter/foundation.dart';
import 'package:quark/models/job.dart';

/// A Google Takeout import the Quark has queued, as
/// `POST /api/v0/photos/takeout-imports` answers (#4446): the job reading the
/// export, the folder its photos go to, and the zips it reads.
@immutable
class QueuedTakeoutImport {
  /// Creates a queued import.
  const QueuedTakeoutImport({
    required this.jobId,
    required this.deviceSerial,
    required this.relPath,
    required this.archives,
  });

  /// The `takeout-import` job; see [JobKinds.takeoutImport].
  final int jobId;

  /// The drive the photos go to. Empty is the internal drive.
  final String deviceSerial;

  /// The "Google Photos" folder beside the zips, where the photos go and the
  /// import leaves its summary.
  final String relPath;

  /// Every zip of the export the import reads, the one chosen among them.
  final List<String> archives;

  /// Reads the Quark's answer.
  factory QueuedTakeoutImport.fromJson(Map<String, dynamic> json) =>
      QueuedTakeoutImport(
        jobId: (json['jobId'] as num?)?.toInt() ?? 0,
        deviceSerial: json['deviceSerial'] as String? ?? '',
        relPath: json['relPath'] as String? ?? '',
        archives: [
          for (final a in json['archives'] as List? ?? const [])
            if (a is String) a,
        ],
      );
}
