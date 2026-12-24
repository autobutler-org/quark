import 'dart:typed_data';

import 'package:quark/utils/chat_outbox_storage_io.dart'
    if (dart.library.js_interop) 'package:quark/utils/chat_outbox_storage_web.dart'
    as platform;

/// Where a device keeps the durable chat outbox of each `(host, userId)`
/// account (#3702): one sealed `outbox.bin` file (or `sessionStorage` entry on
/// web) and the random device key that feeds its two-half envelope key.
///
/// This layer moves only encrypted bytes and keys. `ChatOutboxController` seals
/// and opens the envelope under a key derived from both the device key and the
/// unlocked chat identity (`ChatOutboxCodec`), so neither half opens the file
/// alone.
abstract interface class ChatOutboxStorage {
  /// Whether this storage targets the browser's `sessionStorage` boundary.
  bool get isWeb;

  /// The base64 device key kept for `(host, userId)`, or null when absent.
  /// Throws when the platform keystore cannot be read.
  Future<String?> readKey(String host, int userId);

  /// Stores [value] as `(host, userId)`'s device key. Throws when the platform
  /// keystore cannot be written.
  Future<void> writeKey(String host, int userId, String value);

  /// The sealed outbox bytes for `(host, userId)`, or null when absent or
  /// unreadable.
  Future<Uint8List?> read(String host, int userId);

  /// Atomically replaces `(host, userId)`'s sealed outbox bytes. Returns true
  /// when written durably, false when dropped (for example after [forget] or
  /// on an I/O error).
  Future<bool> write(String host, int userId, Uint8List sealed);

  /// Deletes `(host, userId)`'s device key first (cryptographic shred), then
  /// its sealed outbox file. Never throws.
  Future<void> forget(String host, int userId);

  /// Deletes every account's device key and outbox file under [host] (called
  /// when a saved Quark is removed from the app). Never throws.
  Future<void> forgetHost(String host);
}

/// This platform's durable outbox storage.
ChatOutboxStorage get chatOutboxStorage => platform.chatOutboxStoragePlatform;
