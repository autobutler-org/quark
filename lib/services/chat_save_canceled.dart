import 'package:quark/services/files_service.dart';

/// Ends a save the person canceled. It is never shown.
class ChatSaveCanceled implements Exception {
  /// Creates the end of a canceled save.
  const ChatSaveCanceled();
}

/// Deletes [landed], what an upload put on the Quark, and throws
/// [ChatSaveCanceled], when [isCanceled] says the person canceled while its
/// last request was on the way. Otherwise the upload stands.
Future<void> undoCanceledUpload(
  List<String> landed,
  bool Function() isCanceled,
) async {
  if (!isCanceled()) return;
  if (landed.isNotEmpty) await FilesService.deleteFiles(landed);
  throw const ChatSaveCanceled();
}
