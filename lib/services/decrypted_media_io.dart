import 'dart:io';

/// Writes [plaintext] to a file in a temporary folder of its own, which the
/// release deletes. [mime] is for the web's blob.
Future<({Uri uri, Future<void> Function() release})>
openDecryptedMediaPlatform({
  required String name,
  required String mime,
  required Stream<List<int>> plaintext,
}) async {
  final dir = await Directory.systemTemp.createTemp('quark-chat-');
  Future<void> release() async {
    try {
      await dir.delete(recursive: true);
    } on FileSystemException {
      // The player has let go of the file. If the platform still holds it,
      // a leftover in the temporary folder is better than a failure.
    }
  }

  try {
    final safe = name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final file = File(
      '${dir.path}/${{'', '.', '..'}.contains(safe) ? 'media' : safe}',
    );
    final raf = await file.open(mode: FileMode.write);
    try {
      await for (final chunk in plaintext) {
        await raf.writeFrom(chunk);
      }
    } finally {
      await raf.close();
    }
    return (uri: file.uri, release: release);
  } on Object {
    await release();
    rethrow;
  }
}
