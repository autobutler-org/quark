import 'dart:typed_data';

import 'package:quark/utils/chat_search_storage_io.dart'
    if (dart.library.js_interop) 'package:quark/utils/chat_search_storage_web.dart'
    as platform;

/// Where a device keeps the chat search index of each Quark it signs in to
/// (#2429): one sealed file per host, and the random key it is sealed with.
///
/// This only moves bytes. `ChatSearchIndexController` seals and opens the
/// file, and the key alone doesn't open it: the unlocked chat identity goes
/// into the file's key too.
abstract interface class ChatSearchStorage {
  /// The base64 device key kept for [host], or null when there is none.
  /// Throws when the platform keystore can't be read.
  Future<String?> readKey(String host);

  /// Keeps [value] as [host]'s device key. Throws when the platform keystore
  /// can't be written, and then nothing should be written under the key.
  Future<void> writeKey(String host, String value);

  /// [host]'s sealed file, or null when there is none or it can't be read.
  Future<Uint8List?> read(String host);

  /// Replaces [host]'s sealed file. A failed write leaves the old file and is
  /// only logged. After [forget], nothing is written until [writeKey] runs.
  Future<void> write(String host, Uint8List sealed);

  /// Deletes [host]'s key, then its file. Never throws.
  Future<void> forget(String host);
}

/// This platform's store, or null on the web, which keeps no chat text.
ChatSearchStorage? get chatSearchStorage => platform.chatSearchStoragePlatform;
