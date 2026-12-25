import 'dart:typed_data';

import 'package:quark/utils/chat_read_cache_storage_io.dart'
    if (dart.library.js_interop) 'package:quark/utils/chat_read_cache_storage_web.dart'
    as platform;

/// One sealed file of the read cache: its [name], its size, and when it was
/// last written.
typedef ChatReadCacheFile = ({String name, int bytes, DateTime modified});

/// Where a device keeps what chat it has read for each `(host, userId)`
/// account, so Chat opens with no connection (#5430): sealed files by name,
/// and the random device key that goes into the key they are sealed under.
///
/// This only moves bytes. `ChatReadCacheController` seals and opens each
/// file under a key made from the device key and the unlocked chat identity
/// together, so neither opens one alone.
abstract interface class ChatReadCacheStorage {
  /// The base64 device key kept for `(host, userId)`, or null with none.
  /// Throws when the platform keystore can't be read.
  Future<String?> readKey(String host, int userId);

  /// Keeps [value] as `(host, userId)`'s device key. Throws when the
  /// platform keystore can't be written, and then nothing should be written
  /// under the key.
  Future<void> writeKey(String host, int userId, String value);

  /// The sealed file [name], or null when there is none or it can't be read.
  Future<Uint8List?> read(String host, int userId, String name);

  /// Replaces the sealed file [name]. A failed write leaves the old file and
  /// is only logged. After [forget], nothing is written until [writeKey]
  /// runs.
  Future<void> write(String host, int userId, String name, Uint8List sealed);

  /// Deletes the file [name] if it is there. Never throws.
  Future<void> delete(String host, int userId, String name);

  /// Every file kept for `(host, userId)`. Empty when it can't be listed.
  Future<List<ChatReadCacheFile>> list(String host, int userId);

  /// Deletes `(host, userId)`'s device key, then its files. Never throws.
  Future<void> forget(String host, int userId);

  /// Deletes every account's device key and files under [host], as when a
  /// saved Quark is removed from the app. Never throws.
  Future<void> forgetHost(String host);
}

/// This platform's store, or null on the web, which keeps no chat history.
ChatReadCacheStorage? get chatReadCacheStorage =>
    platform.chatReadCacheStoragePlatform;
