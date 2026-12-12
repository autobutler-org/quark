import 'package:quark/models/duplicate_group.dart';

/// The cleanup review from `GET /api/v0/photos/cleanup` (#3500): bursts,
/// screenshots and very large videos, each section with how many there are
/// in all, since the Quark lists only the first of a long one.
class CleanupQueue {
  const CleanupQueue({
    this.bursts = const [],
    this.burstTotal = 0,
    this.screenshots = const [],
    this.screenshotTotal = 0,
    this.largeVideos = const [],
    this.largeVideoTotal = 0,
  });

  /// The bursts, newest first; each one's frames lead with the frame Photos
  /// shows first.
  final List<List<CleanupItem>> bursts;

  /// How many bursts there are, listed or not.
  final int burstTotal;

  /// The screenshots, newest first.
  final List<CleanupItem> screenshots;

  /// How many screenshots there are, listed or not.
  final int screenshotTotal;

  /// The very large videos, largest first.
  final List<CleanupItem> largeVideos;

  /// How many very large videos there are, listed or not.
  final int largeVideoTotal;

  factory CleanupQueue.fromJson(Map<String, dynamic> json) {
    List<CleanupItem> items(Object? list) => [
      for (final item in (list as List<dynamic>? ?? const []))
        CleanupItem.fromJson(item as Map<String, dynamic>),
    ];
    return CleanupQueue(
      bursts: [
        for (final b in (json['bursts'] as List<dynamic>? ?? const []))
          items((b as Map<String, dynamic>)['photos']),
      ],
      burstTotal: (json['burstTotal'] as num?)?.toInt() ?? 0,
      screenshots: items(json['screenshots']),
      screenshotTotal: (json['screenshotTotal'] as num?)?.toInt() ?? 0,
      largeVideos: items(json['largeVideos']),
      largeVideoTotal: (json['largeVideoTotal'] as num?)?.toInt() ?? 0,
    );
  }
}

/// One photo or video in a [CleanupQueue]. [copy] is what a burst frame is
/// merged by, with the account's own favorite and albums on it (#4185).
class CleanupItem {
  const CleanupItem({
    required this.copy,
    required this.fileName,
    this.size = 0,
    this.mtime = 0,
    this.isVideo = false,
  });

  /// The file's drive and path, and what the account did with it.
  final DuplicateCopy copy;

  /// The file name.
  final String fileName;

  /// The file's size in bytes.
  final int size;

  /// When the file arrived, in Unix seconds.
  final int mtime;

  /// Whether it is a video.
  final bool isVideo;

  /// Unique across the review: the drive and the path.
  String get id => '${copy.deviceSerial}:${copy.relPath}';

  factory CleanupItem.fromJson(Map<String, dynamic> json) => CleanupItem(
    copy: DuplicateCopy.fromJson(json),
    fileName: json['fileName'] as String? ?? '',
    size: (json['size'] as num?)?.toInt() ?? 0,
    mtime: (json['mtime'] as num?)?.toInt() ?? 0,
    isVideo: json['isVideo'] as bool? ?? false,
  );
}
