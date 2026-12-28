import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:quark/services/chat_save_canceled.dart';
import 'package:quark/services/decrypted_media.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/web_download_stub.dart'
    if (dart.library.html) 'package:quark/utils/web_download_web.dart'
    as web_download;

/// How long the browser gets to start reading the download before its blob is
/// let go.
const _downloadGrace = Duration(minutes: 1);

/// The browser has no file to hand to a save dialog. The plaintext goes into
/// a blob piece by piece, which the browser may keep on disk, and is
/// downloaded from its URL.
Future<String?> saveChatAttachmentToDevicePlatform({
  required Stream<List<int>> plaintext,
  required String fileName,
}) async {
  final media = await openDecryptedMedia(
    name: fileName,
    mime: 'application/octet-stream',
    plaintext: plaintext,
  );
  Timer(_downloadGrace, () => unawaited(media.release()));
  return web_download.saveUrlForDownload(media.uri, fileName);
}

/// The browser has no path to upload from. The bytes go through the same
/// form upload as a file picked on the web, and a taken name is kept.
Future<void> uploadChatAttachmentToFolderPlatform({
  required Stream<List<int>> plaintext,
  required String folder,
  required String fileName,
  required bool Function() isCanceled,
}) async {
  final bytes = await _collect(plaintext);
  if (isCanceled()) throw const ChatSaveCanceled();
  final landed = await FilesService.uploadFilesFromFormData(toRootDir(folder), [
    http.MultipartFile.fromBytes('files', bytes, filename: fileName),
  ], keepBoth: true);
  await undoCanceledUpload(landed, isCanceled);
}

Future<Uint8List> _collect(Stream<List<int>> plaintext) async {
  final builder = BytesBuilder(copy: false);
  await for (final chunk in plaintext) {
    builder.add(chunk);
  }
  return builder.takeBytes();
}
