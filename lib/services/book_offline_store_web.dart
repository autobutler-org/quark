import 'dart:typed_data';

import 'package:quark/models/book_offline_record.dart';
import 'package:quark/services/book_offline_store.dart';

/// Web no-op stub for [BookOfflineStorage] (#4920, Decision 3 Option W1).
///
/// Quark Web stays online-only in v1 because a browser cannot boot Flutter Web
/// offline without a full PWA Service Worker; keeping the interface
/// platform-abstracted lets an OPFS + Service Worker backend plug in later.
class WebBookOfflineStore implements BookOfflineStorage {
  /// Creates the web no-op store.
  const WebBookOfflineStore();

  @override
  bool get isSupported => false;

  @override
  Future<List<BookOfflineRecord>> listBooks(String scope) async => const [];

  @override
  Future<BookOfflineRecord?> getBook(String scope, String bookKey) async =>
      null;

  @override
  Future<bool> hasStagingFile(
    String scope,
    String bookKey,
    String relativePath,
  ) async => false;

  @override
  Future<int?> stagingFileLength(
    String scope,
    String bookKey,
    String relativePath,
  ) async => null;

  @override
  Future<Uint8List?> readStagingBytes(
    String scope,
    String bookKey,
    String relativePath,
  ) async => null;

  @override
  Future<void> writeStagingBytes(
    String scope,
    String bookKey,
    String relativePath,
    Uint8List bytes,
  ) async {}

  @override
  Future<int> writeStagingStream(
    String scope,
    String bookKey,
    String relativePath,
    Stream<List<int>> stream, {
    bool append = false,
    void Function(int bytesWritten)? onProgress,
    bool Function()? isCanceled,
  }) async => 0;

  @override
  Future<void> clearStaging(String scope, String bookKey) async {}

  @override
  Future<int> commitStaging(String scope, BookOfflineRecord record) async => 0;

  @override
  Future<Uint8List?> readBundleBytes(
    String scope,
    String bookKey,
    String relativePath,
  ) async => null;

  @override
  Future<String?> resolveBundleFilePath(
    String scope,
    String bookKey,
    String relativePath,
  ) async => null;

  @override
  Future<void> removeBook(String scope, String bookKey) async {}

  @override
  Future<void> removeAll(String scope) async {}

  @override
  Future<void> forget({required String host, String? account}) async {}
}

/// The web offline book store stub.
const BookOfflineStorage bookOfflineStorePlatform = WebBookOfflineStore();
