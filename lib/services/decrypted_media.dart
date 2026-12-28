import 'package:quark/services/decrypted_media_io.dart'
    if (dart.library.js_interop) 'package:quark/services/decrypted_media_web.dart';

/// Decrypted media a player can open: its [uri], and what frees it once the
/// player has let go.
typedef DecryptedMedia = ({Uri uri, Future<void> Function() release});

/// Puts [plaintext], the bytes of a file called [name] of type [mime], where
/// a player can open it: a temporary file on a device, a blob URL in a
/// browser. The caller releases it.
Future<DecryptedMedia> openDecryptedMedia({
  required String name,
  required String mime,
  required Stream<List<int>> plaintext,
}) => openDecryptedMediaPlatform(name: name, mime: mime, plaintext: plaintext);
