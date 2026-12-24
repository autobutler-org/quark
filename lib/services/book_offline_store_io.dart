import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:quark/models/book_offline_record.dart';
import 'package:quark/services/book_offline_store.dart';
import 'package:quark/utils/backup_exclusion.dart';
import 'package:quark/utils/book_offline_config.dart';

/// Native (`dart:io`) implementation of [BookOfflineStorage] (#4920).
///
/// Stores kept books privately under `<appSupport>/offline_books/<scopeHash>/`:
/// - `index.json` (atomically updated via `.tmp` + rename)
/// - `<bookHash>/` committed book bundle (`meta.json`, `cover.jpg`,
///   `manifest.json`, `chapters/*.ndjson`, `parts/*.bin`, `book.pdf`,
///   `comic_manifest.json`, `pages/*.bin`)
/// - `<bookHash>.staging/` resumable in-progress download directory
///
/// Marks the root directory to stay out of iCloud backups on iOS via
/// [excludeFromBackup]; Android excludes `offline_books` via backup rules XML.
class IoBookOfflineStore implements BookOfflineStorage {
  /// Creates a file-backed store. Tests pass [root] pointing at a temporary
  /// directory.
  IoBookOfflineStore({Future<Directory?> Function()? root})
    : _resolveRoot = root ?? _defaultRoot;

  final Future<Directory?> Function() _resolveRoot;
  Future<Directory?>? _rootFuture;
  bool _backupExcluded = false;
  Future<void> _indexTail = Future.value();

  static Future<Directory?> _defaultRoot() async {
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      return null;
    }
    try {
      final base = await getApplicationSupportDirectory();
      return Directory('${base.path}/${BookOfflineConfig.directoryName}');
    } catch (e) {
      debugPrint('[book_offline_store_io.dart] no support directory: $e');
      return null;
    }
  }

  @override
  bool get isSupported => true;

  bool get _isDisabledInTest =>
      identical(_resolveRoot, _defaultRoot) &&
      Platform.environment.containsKey('FLUTTER_TEST');

  Future<Directory?> _root() {
    if (_isDisabledInTest) return SynchronousFuture<Directory?>(null);
    return _rootFuture ??= Future.sync(_resolveRoot).then<Directory?>(
      (dir) async {
        if (dir == null) return null;
        if (!_backupExcluded) {
          _backupExcluded = true;
          await dir.create(recursive: true);
          await excludeFromBackup(dir.path);
        }
        return dir;
      },
      onError: (Object e) {
        debugPrint('[book_offline_store_io.dart] root failed: $e');
        return null;
      },
    );
  }

  Future<Directory?> _scopeDir(String scope, {bool create = false}) async {
    final root = await _root();
    if (root == null) return null;
    final dir = Directory('${root.path}/${bookOfflineHash(scope)}');
    if (create && !await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  String _bookDirName(String bookKey) => bookOfflineHash(bookKey);

  File _safeChildFile(Directory parent, String relativePath) {
    final clean = relativePath
        .replaceAll('\\', '/')
        .split('/')
        .where((segment) => segment.isNotEmpty && segment != '.')
        .toList(growable: false);
    if (clean.isEmpty || clean.any((segment) => segment == '..')) {
      throw ArgumentError.value(relativePath, 'relativePath', 'invalid path');
    }
    return File('${parent.path}/${clean.join('/')}');
  }

  Future<T> _serializeIndex<T>(Future<T> Function() fn) {
    final next = _indexTail.then((_) => fn());
    _indexTail = next.then<void>((_) {}, onError: (_) {});
    return next;
  }

  @override
  Future<List<BookOfflineRecord>> listBooks(String scope) => _isDisabledInTest
      ? SynchronousFuture(const <BookOfflineRecord>[])
      : _serializeIndex(() async {
          final records = await _readIndexLocked(scope);
          return List.unmodifiable(records.values);
        });

  @override
  Future<BookOfflineRecord?> getBook(String scope, String bookKey) =>
      _isDisabledInTest
      ? SynchronousFuture(null)
      : _serializeIndex(() async {
          final records = await _readIndexLocked(scope);
          return records[bookKey];
        });

  @override
  Future<bool> hasStagingFile(
    String scope,
    String bookKey,
    String relativePath,
  ) async {
    final scopeDir = await _scopeDir(scope);
    if (scopeDir == null) return false;
    final staging = Directory(
      '${scopeDir.path}/${_bookDirName(bookKey)}.staging',
    );
    return _safeChildFile(staging, relativePath).exists();
  }

  @override
  Future<int?> stagingFileLength(
    String scope,
    String bookKey,
    String relativePath,
  ) async {
    final scopeDir = await _scopeDir(scope);
    if (scopeDir == null) return null;
    final staging = Directory(
      '${scopeDir.path}/${_bookDirName(bookKey)}.staging',
    );
    final file = _safeChildFile(staging, relativePath);
    if (!await file.exists()) return null;
    return file.length();
  }

  @override
  Future<Uint8List?> readStagingBytes(
    String scope,
    String bookKey,
    String relativePath,
  ) async {
    final scopeDir = await _scopeDir(scope);
    if (scopeDir == null) return null;
    final staging = Directory(
      '${scopeDir.path}/${_bookDirName(bookKey)}.staging',
    );
    final file = _safeChildFile(staging, relativePath);
    if (!await file.exists()) return null;
    return file.readAsBytes();
  }

  @override
  Future<void> writeStagingBytes(
    String scope,
    String bookKey,
    String relativePath,
    Uint8List bytes,
  ) async {
    final scopeDir = await _scopeDir(scope, create: true);
    if (scopeDir == null) {
      throw const BookOfflineLowDiskException();
    }
    final staging = Directory(
      '${scopeDir.path}/${_bookDirName(bookKey)}.staging',
    );
    final target = _safeChildFile(staging, relativePath);
    final tmp = File('${target.path}.tmp');
    try {
      await target.parent.create(recursive: true);
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(target.path);
    } on FileSystemException catch (e) {
      await _tryDeleteFile(tmp);
      if (_isNoSpaceError(e)) {
        throw const BookOfflineLowDiskException();
      }
      rethrow;
    }
  }

  @override
  Future<int> writeStagingStream(
    String scope,
    String bookKey,
    String relativePath,
    Stream<List<int>> stream, {
    bool append = false,
    void Function(int bytesWritten)? onProgress,
    bool Function()? isCanceled,
  }) async {
    final scopeDir = await _scopeDir(scope, create: true);
    if (scopeDir == null) {
      throw const BookOfflineLowDiskException();
    }
    final staging = Directory(
      '${scopeDir.path}/${_bookDirName(bookKey)}.staging',
    );
    final target = _safeChildFile(staging, relativePath);
    await target.parent.create(recursive: true);
    var written = append && await target.exists() ? await target.length() : 0;
    IOSink? sink;
    try {
      final opened = target.openWrite(
        mode: append ? FileMode.append : FileMode.write,
      );
      sink = opened;
      await for (final chunk in stream) {
        if (isCanceled?.call() == true) {
          sink = null;
          await opened.close();
          throw const BookOfflineCanceledException();
        }
        opened.add(chunk);
        written += chunk.length;
        onProgress?.call(written);
      }
      await opened.flush();
      sink = null;
      await opened.close();
      return written;
    } on FileSystemException catch (e) {
      await sink?.close();
      if (_isNoSpaceError(e)) {
        throw const BookOfflineLowDiskException();
      }
      rethrow;
    } catch (_) {
      await sink?.close();
      rethrow;
    }
  }

  @override
  Future<void> clearStaging(String scope, String bookKey) async {
    final scopeDir = await _scopeDir(scope);
    if (scopeDir == null) return;
    final staging = Directory(
      '${scopeDir.path}/${_bookDirName(bookKey)}.staging',
    );
    if (await staging.exists()) {
      await staging.delete(recursive: true);
    }
  }

  @override
  Future<int> commitStaging(String scope, BookOfflineRecord record) =>
      _serializeIndex(() async {
        final scopeDir = await _scopeDir(scope, create: true);
        if (scopeDir == null) {
          throw const BookOfflineLowDiskException();
        }
        final hash = _bookDirName(record.bookKey);
        final staging = Directory('${scopeDir.path}/$hash.staging');
        final committed = Directory('${scopeDir.path}/$hash');
        if (!await staging.exists()) {
          throw StateError('Missing staging directory for ${record.bookKey}');
        }

        try {
          // Compute exact payload bytes before writing meta.json.
          final payloadBytes = await _directorySize(staging);
          final metaFile = File('${staging.path}/meta.json');
          final prelim = BookOfflineRecord(
            bookKey: record.bookKey,
            deviceSerial: record.deviceSerial,
            deviceName: record.deviceName,
            path: record.path,
            fileName: record.fileName,
            title: record.title,
            authors: record.authors,
            series: record.series,
            seriesIndex: record.seriesIndex,
            size: record.size,
            mtime: record.mtime,
            format: record.format,
            hasCover: record.hasCover,
            coverVersion: record.coverVersion,
            bundleKind: record.bundleKind,
            bundleBytes: payloadBytes,
            downloadedAt: record.downloadedAt,
          );
          final metaBytes = utf8.encode(
            jsonEncode({
              'version': BookOfflineConfig.formatVersion,
              'record': prelim.toJson(),
            }),
          );
          await metaFile.writeAsBytes(metaBytes, flush: true);
          final totalBytes = payloadBytes + metaBytes.length;

          final finalRecord = BookOfflineRecord(
            bookKey: prelim.bookKey,
            deviceSerial: prelim.deviceSerial,
            deviceName: prelim.deviceName,
            path: prelim.path,
            fileName: prelim.fileName,
            title: prelim.title,
            authors: prelim.authors,
            series: prelim.series,
            seriesIndex: prelim.seriesIndex,
            size: prelim.size,
            mtime: prelim.mtime,
            format: prelim.format,
            hasCover: prelim.hasCover,
            coverVersion: prelim.coverVersion,
            bundleKind: prelim.bundleKind,
            bundleBytes: totalBytes,
            downloadedAt: prelim.downloadedAt,
          );

          if (await committed.exists()) {
            await committed.delete(recursive: true);
          }
          await staging.rename(committed.path);

          final records = await _readIndexLocked(scope);
          records[finalRecord.bookKey] = finalRecord;
          await _writeIndexLocked(scope, scopeDir, records);
          return totalBytes;
        } on FileSystemException catch (e) {
          if (_isNoSpaceError(e)) {
            throw BookOfflineLowDiskException(bookTitle: record.displayTitle);
          }
          rethrow;
        }
      });

  @override
  Future<Uint8List?> readBundleBytes(
    String scope,
    String bookKey,
    String relativePath,
  ) {
    if (_isDisabledInTest) return SynchronousFuture(null);
    return _readBundleBytes(scope, bookKey, relativePath);
  }

  Future<Uint8List?> _readBundleBytes(
    String scope,
    String bookKey,
    String relativePath,
  ) async {
    final scopeDir = await _scopeDir(scope);
    if (scopeDir == null) return null;
    final bundle = Directory('${scopeDir.path}/${_bookDirName(bookKey)}');
    final file = _safeChildFile(bundle, relativePath);
    if (!await file.exists()) return null;
    return file.readAsBytes();
  }

  @override
  Future<String?> resolveBundleFilePath(
    String scope,
    String bookKey,
    String relativePath,
  ) {
    if (_isDisabledInTest) return SynchronousFuture(null);
    return _resolveBundleFilePath(scope, bookKey, relativePath);
  }

  Future<String?> _resolveBundleFilePath(
    String scope,
    String bookKey,
    String relativePath,
  ) async {
    final scopeDir = await _scopeDir(scope);
    if (scopeDir == null) return null;
    final bundle = Directory('${scopeDir.path}/${_bookDirName(bookKey)}');
    final file = _safeChildFile(bundle, relativePath);
    if (!await file.exists()) return null;
    return file.path;
  }

  @override
  Future<void> removeBook(String scope, String bookKey) => _isDisabledInTest
      ? SynchronousFuture(null)
      : _serializeIndex(() async {
          final scopeDir = await _scopeDir(scope);
          if (scopeDir == null) return;
          final hash = _bookDirName(bookKey);
          final committed = Directory('${scopeDir.path}/$hash');
          final staging = Directory('${scopeDir.path}/$hash.staging');
          if (await committed.exists()) {
            await committed.delete(recursive: true);
          }
          if (await staging.exists()) {
            await staging.delete(recursive: true);
          }
          final records = await _readIndexLocked(scope);
          if (records.remove(bookKey) != null) {
            await _writeIndexLocked(scope, scopeDir, records);
          }
        });

  @override
  Future<void> removeAll(String scope) => _isDisabledInTest
      ? SynchronousFuture(null)
      : _serializeIndex(() async {
          final scopeDir = await _scopeDir(scope);
          if (scopeDir != null && await scopeDir.exists()) {
            await scopeDir.delete(recursive: true);
          }
        });

  @override
  Future<void> forget({required String host, String? account}) =>
      _isDisabledInTest
      ? SynchronousFuture(null)
      : _serializeIndex(() async {
          final root = await _root();
          if (root == null || !await root.exists()) return;
          final trimmedHost = host.trim();
          if (trimmedHost.isEmpty) return;

          if (account != null && account.trim().isNotEmpty) {
            final scope = bookOfflineScopeKey(trimmedHost, account);
            final dir = Directory('${root.path}/${bookOfflineHash(scope)}');
            if (await dir.exists()) {
              await dir.delete(recursive: true);
            }
            return;
          }

          // Remove every account directory belonging to [trimmedHost].
          await for (final entity in root.list()) {
            if (entity is! Directory) continue;
            final indexFile = File('${entity.path}/index.json');
            if (!await indexFile.exists()) continue;
            try {
              final decoded = jsonDecode(await indexFile.readAsString());
              if (decoded is Map<String, dynamic>) {
                final scope = decoded['scope'] as String? ?? '';
                final sep = scope.indexOf('\u0000');
                final dirHost = sep >= 0 ? scope.substring(0, sep) : scope;
                if (dirHost == trimmedHost) {
                  await entity.delete(recursive: true);
                }
              }
            } catch (_) {
              // Skip unreadable directory; never break host removal.
            }
          }
        });

  Future<Map<String, BookOfflineRecord>> _readIndexLocked(String scope) async {
    final scopeDir = await _scopeDir(scope);
    if (scopeDir == null) return <String, BookOfflineRecord>{};
    final indexFile = File('${scopeDir.path}/index.json');
    if (!await indexFile.exists()) return <String, BookOfflineRecord>{};
    try {
      final decoded = jsonDecode(await indexFile.readAsString());
      if (decoded is! Map<String, dynamic>) {
        return <String, BookOfflineRecord>{};
      }
      if (decoded['version'] != BookOfflineConfig.formatVersion) {
        return <String, BookOfflineRecord>{};
      }
      if (decoded['scope'] != scope) {
        return <String, BookOfflineRecord>{};
      }
      final rawBooks = decoded['books'];
      if (rawBooks is! List) return <String, BookOfflineRecord>{};
      final result = <String, BookOfflineRecord>{};
      for (final item in rawBooks.whereType<Map<String, dynamic>>()) {
        final record = BookOfflineRecord.fromJson(item);
        if (record != null) {
          result[record.bookKey] = record;
        }
      }
      return result;
    } catch (e) {
      debugPrint('[book_offline_store_io.dart] index read failed: $e');
      return <String, BookOfflineRecord>{};
    }
  }

  Future<void> _writeIndexLocked(
    String scope,
    Directory scopeDir,
    Map<String, BookOfflineRecord> records,
  ) async {
    await scopeDir.create(recursive: true);
    final indexFile = File('${scopeDir.path}/index.json');
    final tmp = File('${indexFile.path}.tmp');
    final encoded = jsonEncode({
      'version': BookOfflineConfig.formatVersion,
      'scope': scope,
      'books': [for (final r in records.values) r.toJson()],
    });
    try {
      await tmp.writeAsString(encoded, flush: true);
      await tmp.rename(indexFile.path);
    } on FileSystemException catch (e) {
      await _tryDeleteFile(tmp);
      if (_isNoSpaceError(e)) {
        throw const BookOfflineLowDiskException();
      }
      rethrow;
    }
  }

  Future<int> _directorySize(Directory dir) async {
    var total = 0;
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        total += await entity.length();
      }
    }
    return total;
  }

  static Future<void> _tryDeleteFile(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  /// Detects OS "no space left on device" (`ENOSPC` 28 on POSIX, `EDQUOT` 122
  /// on Linux, `ERROR_DISK_FULL` 112 on Windows).
  static bool _isNoSpaceError(FileSystemException e) {
    final code = e.osError?.errorCode;
    return code == 28 || code == 112 || code == 122;
  }
}

/// The native offline book store.
final BookOfflineStorage bookOfflineStorePlatform = IoBookOfflineStore();
