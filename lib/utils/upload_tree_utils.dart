import 'package:desktop_drop/desktop_drop.dart';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:quark/services/upload_chunk_source.dart';
import 'package:quark/utils/file_browser_path_utils.dart';

/// How deep we walk into a dropped or picked folder before giving up.
///
/// Nothing in a browser drop is cyclic today, but the tree is attacker-shaped
/// input and walking it is recursive, so it gets a ceiling.
const int kMaxUploadDepth = 16;

/// Above this file count, a folder upload asks for confirmation before anything
/// is sent (#6092).
const int kLargeUploadConfirmThreshold = 2000;

/// Hard ceiling on the files one folder upload will hold in memory (#6092).
///
/// Uploads stream one file at a time, so this bounds only the [PendingUpload]
/// list in a browser tab or desktop client when someone picks or drops an
/// entire drive, while sitting well above real photo libraries.
const int kMaxUploadFiles = 200000;

/// A file waiting to be uploaded, and where it belongs relative to the upload
/// root.
///
/// [build] is deferred on purpose: a folder upload of any size cannot hold
/// every file's bytes at once, so the caller builds each multipart file
/// immediately before sending it and lets it go afterwards.
///
/// [openChunkSource] is the large-file route added by #1629. Deferring it too
/// serves a second purpose: opening the file is how its size becomes known,
/// and the size is what decides between a session and today's single multipart
/// POST.
class PendingUpload {
  const PendingUpload({
    required this.relativeDir,
    required this.name,
    required this.build,
    this.sizeBytes,
    this.openChunkSource,
    this.renderThumbnail,
    this.renderPreview,
  });

  /// Directory relative to the upload root, `''` for the root itself.
  /// Always already sanitized — see [sanitizeRelativeDir].
  final String relativeDir;

  /// File name, for progress and error messages.
  final String name;

  /// File size in bytes when known up front, or null when unknown until opened.
  final int? sizeBytes;

  final Future<http.MultipartFile?> Function() build;

  /// Opens this file for ranged reads, or null when the platform can only hand
  /// over the whole thing at once.
  ///
  /// Null on a [PendingUpload] built the old way, which is what keeps every
  /// existing caller working: a file with no chunk source simply takes the
  /// single-request path however large it is.
  final Future<UploadChunkSource?> Function()? openChunkSource;

  /// Renders the thumbnail this file uploads with (#2379), a JPEG, or null
  /// where the platform renders none. Called once per file, when it is about
  /// to be sent.
  final Future<Uint8List?> Function()? renderThumbnail;

  /// Renders the screen-sized preview this file uploads with when it is a
  /// HEIC or a video (#4470), a JPEG, or null where the platform renders
  /// none. Called once per file, beside [renderThumbnail].
  final Future<Uint8List?> Function()? renderPreview;
}

/// The outcome of collecting files from a picked or dropped folder.
class DropFlattenResult {
  const DropFlattenResult({
    required this.uploads,
    this.truncated = false,
    this.skippedTooDeep = 0,
    this.skippedOverLimit = 0,
    this.skippedUnreadable = 0,
    this.maxFiles = kMaxUploadFiles,
    this.maxDepth = kMaxUploadDepth,
    this.canceled = false,
  });

  /// Empty outcome when the user dismissed the folder picker without choosing.
  const DropFlattenResult.canceled()
    : uploads = const [],
      truncated = false,
      skippedTooDeep = 0,
      skippedOverLimit = 0,
      skippedUnreadable = 0,
      maxFiles = kMaxUploadFiles,
      maxDepth = kMaxUploadDepth,
      canceled = true;

  final List<PendingUpload> uploads;

  /// True when [maxFiles] was reached and remaining files were left out.
  final bool truncated;

  /// Number of directories left unread because they sat deeper than
  /// [maxDepth].
  final int skippedTooDeep;

  /// Number of files left out past [maxFiles].
  final int skippedOverLimit;

  /// Number of files or directories left out because they could not be read
  /// or carried an unsafe path.
  final int skippedUnreadable;

  /// The file ceiling applied during this walk.
  final int maxFiles;

  /// The depth cap applied during this walk.
  final int maxDepth;

  /// True when the user dismissed the folder picker without choosing a folder.
  final bool canceled;

  /// Whether anything in the chosen folder or drop was left out.
  bool get hasSkipped =>
      truncated ||
      skippedOverLimit > 0 ||
      skippedTooDeep > 0 ||
      skippedUnreadable > 0;

  /// Whether the user should confirm before uploading, because the batch has
  /// more than [confirmThreshold] files or hit [maxFiles] (#6092).
  bool needsConfirmation({
    int confirmThreshold = kLargeUploadConfirmThreshold,
  }) =>
      uploads.isNotEmpty &&
      (uploads.length > confirmThreshold || truncated || skippedOverLimit > 0);
}

/// Formats [value] with a comma between each group of three digits (`51,204`).
String formatUploadCount(int value) {
  final digits = value.abs().toString();
  final grouped = StringBuffer(value < 0 ? '-' : '');
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) {
      grouped.write(',');
    }
    grouped.write(digits[i]);
  }
  return grouped.toString();
}

/// Human-readable summary of anything left out of [result], or null when every
/// file in the chosen folder was queued (#6092).
String? uploadSkipNote(DropFlattenResult result) {
  final parts = <String>[];
  if (result.skippedOverLimit > 0) {
    final noun = result.skippedOverLimit == 1 ? 'file' : 'files';
    parts.add(
      'Skipped ${formatUploadCount(result.skippedOverLimit)} $noun over the '
      '${formatUploadCount(result.maxFiles)}-file limit',
    );
  } else if (result.truncated) {
    parts.add(
      'Stopped at the first ${formatUploadCount(result.maxFiles)} files',
    );
  }
  if (result.skippedTooDeep > 0) {
    parts.add(
      'Skipped ${formatUploadCount(result.skippedTooDeep)} folders nested '
      'deeper than ${result.maxDepth} levels',
    );
  }
  if (result.skippedUnreadable > 0) {
    final noun = result.skippedUnreadable == 1
        ? 'unreadable item'
        : 'unreadable items';
    parts.add('Skipped ${formatUploadCount(result.skippedUnreadable)} $noun');
  }
  return parts.isEmpty ? null : parts.join('; ');
}

/// Title for the large-folder upload confirmation dialog (#6092).
String largeUploadConfirmTitle(int fileCount) =>
    'Upload ${formatUploadCount(fileCount)} '
    '${fileCount == 1 ? 'file' : 'files'}?';

/// Body copy for the large-folder upload confirmation dialog (#6092).
String largeUploadConfirmBody(
  DropFlattenResult result, {
  int confirmThreshold = kLargeUploadConfirmThreshold,
}) {
  final note = uploadSkipNote(result);
  final large = result.uploads.length > confirmThreshold;
  const tail = 'This can take several hours. You can cancel at any time.';
  if (note == null) {
    return tail;
  }
  if (large) {
    return '$note.\n\n$tail';
  }
  return '$note. You can cancel at any time.';
}

/// Normalizes a relative directory, or returns null if it tries to escape.
///
/// The upload endpoint deliberately drops any directory in a multipart
/// filename (`path.Join(rootDir, filepath.Base(fileName))`) as traversal
/// protection, so structure has to travel through `rootDir` instead. That
/// makes `rootDir` the thing an attacker would aim at, and it is derived from
/// names the browser handed us — so it gets validated here, once, for every
/// caller.
///
/// Returns `''` for the upload root itself. Returns null when any segment is
/// `..`, which is the case a caller must refuse rather than clean up.
String? sanitizeRelativeDir(String raw) {
  final segments = raw.replaceAll(r'\', '/').split('/');
  final kept = <String>[];
  for (final segment in segments) {
    final trimmed = segment.trim();
    if (trimmed.isEmpty || trimmed == '.') {
      continue;
    }
    if (trimmed == '..') {
      return null;
    }
    kept.add(trimmed);
  }
  return kept.join('/');
}

/// The directory part of a path relative to the upload root.
///
/// `photos/2024/a.jpg` → `photos/2024`, and a bare `a.jpg` → `''`.
String relativeDirOf(String relativePath) {
  final normalized = relativePath.replaceAll(r'\', '/');
  final lastSlash = normalized.lastIndexOf('/');
  if (lastSlash < 0) {
    return '';
  }
  return normalized.substring(0, lastSlash);
}

/// Where [relativeDir] lands under [uploadPath].
String uploadTargetPath(String uploadPath, String relativeDir) {
  if (relativeDir.isEmpty) {
    return uploadPath;
  }
  return joinPath(uploadPath, relativeDir);
}

/// Groups uploads by their target directory, preserving encounter order.
///
/// One group is one nested upload request, so a folder of 500 files spread
/// over 10 directories is 10 destinations rather than 500 guesses.
Map<String, List<PendingUpload>> groupByRelativeDir(
  List<PendingUpload> uploads,
) {
  final grouped = <String, List<PendingUpload>>{};
  for (final upload in uploads) {
    (grouped[upload.relativeDir] ??= <PendingUpload>[]).add(upload);
  }
  return grouped;
}

/// Collects files returned by a flat folder picker (such as `<input webkitdirectory>`)
/// into a [DropFlattenResult], enforcing [maxDepth] and [maxFiles] while
/// counting everything left out (#6092).
DropFlattenResult collectPickedFolderUploads<T>({
  required int itemCount,
  required T? Function(int index) itemAt,
  required String Function(T item) nameOf,
  required String Function(T item) relativePathOf,
  required PendingUpload Function(T item, String relativeDir, String name)
  toPendingUpload,
  int? maxDepth = kMaxUploadDepth,
  int maxFiles = kMaxUploadFiles,
}) {
  final uploads = <PendingUpload>[];
  final seen = <String>{};
  final tooDeepFolders = <String>{};
  var skippedOverLimit = 0;
  var skippedUnreadable = 0;

  for (var i = 0; i < itemCount; i++) {
    final item = itemAt(i);
    if (item == null) {
      skippedUnreadable++;
      continue;
    }

    final name = nameOf(item).trim();
    if (name.isEmpty) {
      skippedUnreadable++;
      continue;
    }

    final rawRelative = relativePathOf(item);
    final relativePath = rawRelative.isNotEmpty ? rawRelative : name;
    final relativeDir = sanitizeRelativeDir(relativeDirOf(relativePath));
    if (relativeDir == null) {
      skippedUnreadable++;
      continue;
    }

    if (maxDepth != null && relativeDir.isNotEmpty) {
      final segments = relativeDir.split('/');
      if (segments.length > maxDepth) {
        tooDeepFolders.add(segments.take(maxDepth + 1).join('/'));
        continue;
      }
    }

    if (!seen.add('$relativeDir/$name')) {
      continue;
    }

    if (uploads.length >= maxFiles) {
      skippedOverLimit++;
      continue;
    }

    uploads.add(toPendingUpload(item, relativeDir, name));
  }

  return DropFlattenResult(
    uploads: uploads,
    truncated: skippedOverLimit > 0,
    skippedTooDeep: tooDeepFolders.length,
    skippedOverLimit: skippedOverLimit,
    skippedUnreadable: skippedUnreadable,
    maxFiles: maxFiles,
    maxDepth: maxDepth ?? kMaxUploadDepth,
  );
}

/// Flattens dropped items to their leaf files, keeping each file's directory.
///
/// A dropped folder arrives as [DropItemDirectory], which is a sibling of
/// [DropItemFile] rather than a subtype — both extend [DropItem]. Filtering on
/// `is! DropItemFile` therefore discards the whole folder even though its
/// contents are sitting in `.children` (#1614).
///
/// A file listed twice at the same place uploads once. A drag from the
/// browser's downloads menu can reach the app with the one file listed twice
/// (#4381), and two files of one name in one directory would land on the same
/// server path anyway.
DropFlattenResult flattenDroppedItems(
  List<DropItem> items, {
  int maxDepth = kMaxUploadDepth,
  int maxFiles = kMaxUploadFiles,
  required Future<http.MultipartFile?> Function(DropItemFile file, String name)
  buildUpload,
  Future<UploadChunkSource?> Function(DropItemFile file)? openChunkSource,
  Future<Uint8List?> Function(DropItemFile file)? renderThumbnail,
}) {
  final uploads = <PendingUpload>[];
  final seen = <String>{};
  var skippedTooDeep = 0;
  var skippedOverLimit = 0;
  var skippedUnreadable = 0;

  void walk(List<DropItem> level, String relativeDir, int depth) {
    for (final item in level) {
      if (item is DropItemDirectory) {
        if (depth >= maxDepth) {
          skippedTooDeep++;
          continue;
        }
        final childDir = sanitizeRelativeDir('$relativeDir/${item.name}');
        if (childDir == null) {
          skippedUnreadable++;
          continue;
        }
        walk(item.children, childDir, depth + 1);
        continue;
      }

      if (item is! DropItemFile) {
        continue;
      }

      final name = item.name.trim();
      if (name.isEmpty) {
        skippedUnreadable++;
        continue;
      }
      if (!seen.add('$relativeDir/$name')) {
        continue;
      }
      if (uploads.length >= maxFiles) {
        skippedOverLimit++;
        continue;
      }
      uploads.add(
        PendingUpload(
          relativeDir: relativeDir,
          name: name,
          build: () => buildUpload(item, name),
          openChunkSource: openChunkSource == null
              ? null
              : () => openChunkSource(item),
          renderThumbnail: renderThumbnail == null
              ? null
              : () => renderThumbnail(item),
        ),
      );
    }
  }

  walk(items, '', 0);

  return DropFlattenResult(
    uploads: uploads,
    truncated: skippedOverLimit > 0,
    skippedTooDeep: skippedTooDeep,
    skippedOverLimit: skippedOverLimit,
    skippedUnreadable: skippedUnreadable,
    maxFiles: maxFiles,
    maxDepth: maxDepth,
  );
}
