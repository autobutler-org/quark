import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:quark/services/client_thumbnails.dart';
import 'package:quark/services/upload_chunk_source_io.dart';
import 'package:quark/utils/upload_tree_utils.dart';

/// Desktop can open a directory chooser; mobile cannot.
///
/// [FilePicker.pickDirectory] is implemented for Linux, macOS and Windows.
/// On Android it returns protected or unusable paths and on iOS there is no
/// equivalent at all, so folder upload is not offered there.
bool get isFolderPickerSupportedPlatform =>
    Platform.isLinux || Platform.isMacOS || Platform.isWindows;

/// Native iOS uses the Files document picker for [FileType.any], which cannot
/// see the Camera Roll. Android's picker already includes the gallery.
bool get isPhotoLibraryPickerNeededPlatform => Platform.isIOS;

/// Asks for a folder on desktop and returns every file under it, with its
/// folder path and any skip counts, for upload (#6092). Symlinks are not
/// followed. Returns [DropFlattenResult.canceled] on mobile or when the user
/// cancels.
Future<DropFlattenResult> pickFolderUploadsPlatform() async {
  if (!isFolderPickerSupportedPlatform) {
    return const DropFlattenResult.canceled();
  }

  final rootUri = await FilePicker.pickDirectory(
    dialogTitle: 'Select folder to upload',
  );
  if (rootUri == null) {
    return const DropFlattenResult.canceled();
  }

  final root = Directory.fromUri(rootUri);
  if (!root.existsSync()) {
    throw FileSystemException('Selected folder does not exist', root.path);
  }

  return walkUploadDirectory(root);
}

/// Walks [root] for upload without following symlinks, enforcing [maxDepth]
/// and [maxFiles] while counting anything left out (#6092).
///
/// No file's bytes are read during the walk: [PendingUpload.build] and
/// [PendingUpload.openChunkSource] open each file only when its turn comes.
@visibleForTesting
Future<DropFlattenResult> walkUploadDirectory(
  Directory root, {
  int maxDepth = kMaxUploadDepth,
  int maxFiles = kMaxUploadFiles,
}) async {
  final uploads = <PendingUpload>[];
  var skippedTooDeep = 0;
  var skippedOverLimit = 0;
  var skippedUnreadable = 0;

  // Iterative depth-first walk with followLinks: false — a symlink out of the
  // chosen folder is exactly the traversal this feature must not perform, and
  // sanitizeRelativeDir cannot see it because the relative path looks ordinary.
  final stack = <(Directory, int)>[(root, 0)];
  while (stack.isNotEmpty) {
    final (currentDir, depth) = stack.removeLast();
    final subdirs = <(Directory, int)>[];
    final files = <File>[];
    Object? firstError;
    var streamErrors = 0;
    final done = Completer<void>();

    currentDir
        .list(followLinks: false)
        .listen(
          (entity) {
            if (entity is Directory) {
              subdirs.add((entity, depth + 1));
            } else if (entity is File) {
              files.add(entity);
            }
          },
          onError: (Object e) {
            debugPrint(
              '[folder_picker_io.dart] Unreadable entry in ${currentDir.path}: $e',
            );
            firstError ??= e;
            streamErrors++;
          },
          onDone: done.complete,
          cancelOnError: false,
        );
    await done.future;

    if (streamErrors > 0) {
      if (depth == 0 &&
          subdirs.isEmpty &&
          files.isEmpty &&
          firstError != null) {
        Error.throwWithStackTrace(firstError!, StackTrace.current);
      }
      skippedUnreadable += streamErrors;
    }

    files.sort((a, b) => a.path.compareTo(b.path));
    for (final entity in files) {
      final relativePath = _relativeTo(root.path, entity.path);
      final relativeDir = sanitizeRelativeDir(relativeDirOf(relativePath));
      final name = _basename(relativePath).trim();
      if (relativeDir == null || name.isEmpty) {
        skippedUnreadable++;
        continue;
      }

      if (uploads.length >= maxFiles) {
        skippedOverLimit++;
        continue;
      }

      final filePath = entity.path;
      uploads.add(
        PendingUpload(
          relativeDir: relativeDir,
          name: name,
          // fromPath streams off disk, so a large folder never lands in memory
          // all at once. Unchanged by #1629: this is the small-file path, and
          // it was already the thing the web side had to be taught.
          build: () async {
            try {
              return await http.MultipartFile.fromPath(
                'files',
                filePath,
                filename: name,
              );
            } catch (e) {
              debugPrint('[folder_picker_io.dart] Failed to read $name: $e');
              return null;
            }
          },
          openChunkSource: () => FileUploadChunkSource.open(filePath),
          renderThumbnail: () => renderThumbnailFromPath(name, filePath),
          renderPreview: () => renderPreviewFromPath(name, filePath),
        ),
      );
    }

    subdirs.sort((a, b) => b.$1.path.compareTo(a.$1.path));
    for (final (subdir, nextDepth) in subdirs) {
      final subRelativePath = _relativeTo(root.path, subdir.path);
      if (sanitizeRelativeDir(subRelativePath) == null) {
        skippedUnreadable++;
        continue;
      }
      if (depth >= maxDepth) {
        skippedTooDeep++;
        continue;
      }
      stack.add((subdir, nextDepth));
    }
  }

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

/// [filePath] expressed relative to [rootPath], with `/` separators.
///
/// Directory.list yields absolute paths under the directory it was given, so
/// stripping that prefix is enough — no path package needed for a job this
/// narrow.
String _relativeTo(String rootPath, String filePath) {
  var relative = filePath;
  if (relative.startsWith(rootPath)) {
    relative = relative.substring(rootPath.length);
  }
  return relative.replaceAll(r'\', '/').replaceAll(RegExp(r'^/+'), '');
}

String _basename(String relativePath) {
  final lastSlash = relativePath.lastIndexOf('/');
  return lastSlash < 0 ? relativePath : relativePath.substring(lastSlash + 1);
}

/// Plain file selection.
///
/// Nothing here reads a file at pick time: every native picker hands back a
/// real path, and pulling the bytes as well would put the whole file in memory
/// for nothing — the same waste #1629 removed from the web side.
///
/// [extensions] narrows the picker to those file types.
Future<List<PendingUpload>> pickFileUploadsPlatform({
  List<String>? extensions,
}) async {
  return _pendingUploadsFromPicker(
    await FilePicker.pickFiles(
      type: extensions == null ? FileType.any : FileType.custom,
      allowedExtensions: extensions,
    ),
  );
}

/// Photos and videos from the device library.
///
/// [FileType.media] is the PHPicker on iOS, which is the Camera Roll.
/// [FileType.any] (used by [pickFileUploadsPlatform]) is the Files app.
Future<List<PendingUpload>> pickPhotoUploadsPlatform() async {
  return _pendingUploadsFromPicker(
    await FilePicker.pickFiles(type: FileType.media),
  );
}

List<PendingUpload> _pendingUploadsFromPicker(List<PlatformFile> result) {
  if (result.isEmpty) {
    return const [];
  }

  final uploads = <PendingUpload>[];
  for (final picked in result) {
    final name = picked.name.trim();
    if (name.isEmpty) {
      continue;
    }

    // A pathless pick cannot happen on a platform this file compiles for
    // (#1787). file_picker derives `path` from a `file:` URI, and every native
    // implementation builds that URI from a filesystem path: Android copies
    // each pick, SAF `content://` ones included, into the app cache and
    // reports the copy; iOS and macOS report `URL.path`; Linux and Windows
    // construct the file from a path. An empty path throws inside the plugin
    // before a `PlatformFile` exists. The check only satisfies the nullable
    // type and says so if a future plugin version breaks that.
    final path = picked.path;
    if (path == null || path.isEmpty) {
      debugPrint('[folder_picker_io.dart] Skipped $name: picker gave no path');
      continue;
    }

    uploads.add(
      PendingUpload(
        relativeDir: '',
        name: name,
        sizeBytes: _fileSizeOrNull(path),
        build: () async {
          try {
            return await http.MultipartFile.fromPath(
              'files',
              path,
              filename: name,
            );
          } catch (e) {
            debugPrint('[folder_picker_io.dart] Failed to read $name: $e');
            return null;
          }
        },
        openChunkSource: () => FileUploadChunkSource.open(path),
        // Rendered with the platform decoders when the file goes (#2379).
        renderThumbnail: () => renderThumbnailFromPath(name, path),
        renderPreview: () => renderPreviewFromPath(name, path),
      ),
    );
  }

  return uploads;
}

int? _fileSizeOrNull(String path) {
  try {
    final stat = File(path).statSync();
    return stat.type == FileSystemEntityType.notFound ? null : stat.size;
  } catch (_) {
    return null;
  }
}
