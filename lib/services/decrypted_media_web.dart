import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// Collects [plaintext] into a blob of type [mime], whose URL the release
/// revokes. A blob has no [name].
Future<({Uri uri, Future<void> Function() release})>
openDecryptedMediaPlatform({
  required String name,
  required String mime,
  required Stream<List<int>> plaintext,
}) async {
  final parts = <JSUint8Array>[];
  await for (final chunk in plaintext) {
    parts.add(Uint8List.fromList(chunk).toJS);
  }
  final blob = web.Blob(parts.toJS, web.BlobPropertyBag(type: mime));
  final url = web.URL.createObjectURL(blob);
  return (
    uri: Uri.parse(url),
    release: () async => web.URL.revokeObjectURL(url),
  );
}
