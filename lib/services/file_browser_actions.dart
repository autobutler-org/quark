import 'package:http/http.dart' as http;
import 'package:quark/models/file_node.dart';
import 'package:quark/models/upload_conflict.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/file_browser_path_utils.dart';

/// Uploads picked files into the folder the file browser is showing. This file holds the file browser's actions
/// that talk to the Quark — upload, new folder, download, move or rename, and extract — so the page only has to
/// call them.
Future<void> uploadMultipartFilesToCurrentPath({
  required String currentPath,
  required List<http.MultipartFile> selectedFiles,
  String? serial,
  UploadConflictChoice? conflict,
}) {
  return FilesService.uploadFilesFromFormData(
    toRootDir(currentPath),
    selectedFiles,
    serial: serial,
    overwrite: conflict == UploadConflictChoice.replace,
    keepBoth: conflict == UploadConflictChoice.keepBoth,
  );
}

Future<void> createFolderAtCurrentPath({
  required String currentPath,
  required String folderName,
  String? serial,
}) {
  return FilesService.createFolder(
    toRootDir(currentPath),
    folderName,
    serial: serial,
  );
}

/// Saves [node] to this device, a folder as a zip. A photo loses what the
/// account removes from downloads (#4177); the result says when its location
/// stayed. Null when the save was canceled.
Future<SavedDownload?> downloadNode({required FileNode node}) {
  final itemName = trimTrailingSlashes(node.name);
  final filePath = node.apiPath;

  return FilesService.saveFile(
    filePath,
    serial: serialOrNull(node.deviceSerial),
    // A folder arrives as a zip archive, so the name offered to the save dialog
    // needs the extension the folder name does not have.
    fileName: node.isDir ? '$itemName.zip' : itemName,
  );
}

/// Moves or renames [node] to [targetInput], a path relative to its folder or
/// an absolute one. [newDeviceSerial] is the destination drive — empty for the
/// internal one — and null keeps the item on the drive it is on.
Future<void> moveRenameNode({
  required FileNode node,
  required String targetInput,
  String? newDeviceSerial,
}) {
  final basePath = parentPath(node.apiPath);
  final oldPath = normalizePath(node.apiPath);
  final targetPath = targetInput.startsWith('/')
      ? normalizePath(targetInput)
      : joinPath(basePath, targetInput);

  final serial = serialOrNull(node.deviceSerial);
  return FilesService.moveFile(
    oldPath,
    targetPath,
    oldDeviceSerial: serial,
    newDeviceSerial: newDeviceSerial == null
        ? serial
        : serialOrNull(newDeviceSerial),
  );
}

Future<void> extractNode({required FileNode node}) {
  return FilesService.extractFile(
    node.apiPath,
    serial: serialOrNull(node.deviceSerial),
  );
}
