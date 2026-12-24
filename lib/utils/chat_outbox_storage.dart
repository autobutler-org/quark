import 'dart:typed_data';

import 'package:quark/utils/chat_outbox_storage_io.dart'
    if (dart.library.js_interop) 'package:quark/utils/chat_outbox_storage_web.dart'
    as platform;

/// Where a device keeps the durable chat outbox of each `(host, userId)`
/// account (#3702): one sealed `outbox.bin` file (or `sessionStorage` entry on
/// web), the random device key that feeds its two-half envelope key, and
/// copied sealed attachment ciphertext files waiting to upload.
///
/// This layer moves only encrypted bytes and keys. `ChatOutboxController` seals
/// and opens the envelope under a key derived from both the device key and the
/// unlocked chat identity (`ChatOutboxCodec`), and seals attachments under
/// per-file keys held inside the encrypted message payload, so plaintext never
/// touches disk.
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

  /// Available free bytes on the volume or storage area holding staged
  /// attachments, or null when the platform cannot report it.
  Future<int?> availableSpaceBytes();

  /// Streams sealed ciphertext [chunks] for [attachmentId] into app storage
  /// atomically. Throws `ChatOutboxLowDiskException` when storage is full or
  /// `ChatOutboxAttachmentTooLargeException` when a web budget is exceeded.
  /// Returns true when written durably, false when dropped (for example after
  /// [forget]).
  Future<bool> writeAttachment(
    String host,
    int userId,
    String attachmentId,
    Stream<List<int>> chunks,
  );

  /// Byte length of staged [attachmentId] in app storage, or null when absent.
  Future<int?> attachmentSize(String host, int userId, String attachmentId);

  /// Opens a stream of staged [attachmentId]'s sealed ciphertext starting at
  /// byte offset [start], or returns null when the file is missing.
  Future<Stream<List<int>>?> openAttachment(
    String host,
    int userId,
    String attachmentId, {
    int start = 0,
  });

  /// Deletes staged [attachmentId] from app storage if present. Never throws.
  Future<void> deleteAttachment(String host, int userId, String attachmentId);

  /// Lists all staged attachment ids currently stored for `(host, userId)`.
  Future<List<String>> listAttachmentIds(String host, int userId);

  /// Deletes `(host, userId)`'s device key first (cryptographic shred), then
  /// its sealed outbox file and any staged attachments. Never throws.
  Future<void> forget(String host, int userId);

  /// Deletes every account's device key, outbox file, and staged attachments
  /// under [host] (called when a saved Quark is removed from the app). Never
  /// throws.
  Future<void> forgetHost(String host);
}

/// This platform's durable outbox storage.
ChatOutboxStorage get chatOutboxStorage => platform.chatOutboxStoragePlatform;
