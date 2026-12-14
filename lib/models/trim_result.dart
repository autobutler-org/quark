import 'package:flutter/foundation.dart';

import 'package:quark/models/job.dart';
import 'package:quark/utils/playback_time.dart';

/// The clip a completed [JobKinds.videoTrim] job saved: where it landed, where
/// it was asked to start, and where it is shown from. That is the requested
/// start, except for a start before the video's first keyframe or past its
/// last frame, or a TS output, where the clip begins on a keyframe instead
/// (#3426).
@immutable
class TrimResult {
  const TrimResult({
    required this.relPath,
    required this.requestedStart,
    required this.actualStart,
  });

  /// The relative path of the saved clip.
  final String relPath;

  /// Where the clip was asked to begin in the source video.
  final Duration requestedStart;

  /// Where the clip begins in the source video.
  final Duration actualStart;

  /// The clip [job] saved, read from its `startMs` param and the `relPath`
  /// and `actualStartMs` in its detail, or null for a job of another kind or
  /// one whose clip has not landed. A missing actual start is the requested
  /// one.
  static TrimResult? fromJob(Job job) {
    final relPath = job.detail['relPath'];
    if (job.kind != JobKinds.videoTrim ||
        relPath is! String ||
        relPath.isEmpty) {
      return null;
    }
    final requested = Duration(
      milliseconds: (job.params['startMs'] as num? ?? 0).toInt(),
    );
    final actual = job.detail['actualStartMs'];
    return TrimResult(
      relPath: relPath,
      requestedStart: requested,
      actualStart: actual is num
          ? Duration(milliseconds: actual.toInt())
          : requested,
    );
  }

  /// The confirmation shown once the clip is saved. When the clip starts at
  /// a different displayed time than [requestedStart], it also says where.
  String get savedMessage {
    final saved = 'Clip saved as ${relPath.split('/').last}.';
    final actual = formatPlaybackTime(actualStart);
    final requested = formatPlaybackTime(requestedStart);
    if (actual == requested) return saved;
    return '$saved It starts at $actual instead of $requested, the closest '
        'point this video can be cut.';
  }
}
