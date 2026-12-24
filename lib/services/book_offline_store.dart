import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:quark/models/book_offline_record.dart';
import 'package:quark/services/book_offline_store_io.dart'
    if (dart.library.js_interop) 'package:quark/services/book_offline_store_web.dart'
    as platform;

/// On-device storage contract for books kept offline (#4920).
///
/// Native platforms store files privately under `getApplicationSupportDirectory`
/// (`book_offline_store_io.dart`), excluded from cloud backups and isolated by
/// `host + account` scope. Web ships a no-op stub (`book_offline_store_web.dart`)
/// where [isSupported] is false (Decision 3, Option W1).
abstract interface class BookOfflineStorage {
  /// Whether this platform supports storing books on device.
  bool get isSupported;

  /// Lists all committed offline books under [scope].
  Future<List<BookOfflineRecord>> listBooks(String scope);

  /// Returns the committed record for [bookKey] under [scope], or null.
  Future<BookOfflineRecord?> getBook(String scope, String bookKey);

  /// Whether [relativePath] already exists in the staging directory for
  /// [bookKey], allowing interrupted downloads to resume without re-fetching.
  Future<bool> hasStagingFile(
    String scope,
    String bookKey,
    String relativePath,
  );

  /// Byte length of [relativePath] in staging for [bookKey], or null if absent.
  Future<int?> stagingFileLength(
    String scope,
    String bookKey,
    String relativePath,
  );

  /// Reads bytes from [relativePath] in staging for [bookKey], or null.
  Future<Uint8List?> readStagingBytes(
    String scope,
    String bookKey,
    String relativePath,
  );

  /// Writes [bytes] atomically to [relativePath] inside staging for [bookKey].
  Future<void> writeStagingBytes(
    String scope,
    String bookKey,
    String relativePath,
    Uint8List bytes,
  );

  /// Streams [stream] to [relativePath] inside staging for [bookKey] without
  /// buffering the whole file in memory. Returns total file bytes after write.
  ///
  /// When [append] is true, appends to an existing partial staging file (for
  /// resumable byte-range downloads). Throws [BookOfflineCanceledException]
  /// when [isCanceled] becomes true, or [BookOfflineLowDiskException] on disk
  /// full (`ENOSPC`).
  Future<int> writeStagingStream(
    String scope,
    String bookKey,
    String relativePath,
    Stream<List<int>> stream, {
    bool append = false,
    void Function(int bytesWritten)? onProgress,
    bool Function()? isCanceled,
  });

  /// Deletes the staging directory for [bookKey] without touching committed
  /// books.
  Future<void> clearStaging(String scope, String bookKey);

  /// Atomically commits staging for [record.bookKey] into the ready bundle
  /// directory, writes `meta.json`, updates `index.json`, and returns the exact
  /// committed bundle byte count.
  Future<int> commitStaging(String scope, BookOfflineRecord record);

  /// Reads bytes from [relativePath] inside a committed book bundle, or null.
  Future<Uint8List?> readBundleBytes(
    String scope,
    String bookKey,
    String relativePath,
  );

  /// Returns an absolute local filesystem path for [relativePath] inside a
  /// committed book bundle, or null when unavailable (including on web).
  Future<String?> resolveBundleFilePath(
    String scope,
    String bookKey,
    String relativePath,
  );

  /// Removes a committed book and any staging files for [bookKey].
  Future<void> removeBook(String scope, String bookKey);

  /// Removes every committed book and staging directory under [scope].
  Future<void> removeAll(String scope);

  /// Deletes stored books for [host] (and only [account] when given), used on
  /// sign-out and when removing a Quark from Settings.
  Future<void> forget({required String host, String? account});
}

/// Deterministic SHA-256 hex digest helper for scope folders, book bundle
/// folders, and reflowable picture part filenames.
String bookOfflineHash(String input) =>
    sha256.convert(utf8.encode(input)).toString();

/// Relative bundle path for a reflowable book's picture [part].
String bookOfflinePartPath(String part) => 'parts/${bookOfflineHash(part)}.bin';

/// Canonical storage scope key matching `quarkAccountScope` format.
String bookOfflineScopeKey(String host, String account) =>
    '${host.trim()}\u0000${account.trim()}';

/// The platform-default offline book store: file-backed on native platforms,
/// no-op stub on web.
BookOfflineStorage get bookOfflineStorage => platform.bookOfflineStorePlatform;
