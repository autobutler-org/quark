import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:quark/utils/chat_read_cache_storage.dart';

/// The chat read cache on native (#5430):
/// `chat_cache/<sha256(host)[0..16]>/<userId>/<name>.bin` under the app's
/// cache directory, and its device key in the platform keystore.
///
/// The cache directory is left out of iCloud and Android backups, so the
/// sealed files stay on the device they were made on. The system may clear it
/// when space runs short; the cache fills again from the Quark. The key is
/// kept for this device only, so a restored backup doesn't carry it.
///
/// Every write goes to `<file>.tmp` and is renamed into place, so a launch
/// never reads half a file. Calls are queued behind one another, so a
/// [forget] issued after a [write] always wins.
class IoChatReadCacheStorage implements ChatReadCacheStorage {
  /// [root] is the directory the host directories live in; a test passes a
  /// temporary one and an in-memory keystore.
  IoChatReadCacheStorage({
    Future<Directory> Function()? root,
    Future<String?> Function(String key)? readSecret,
    Future<void> Function(String key, String value)? writeSecret,
    Future<void> Function(String key)? deleteSecret,
  }) : _root = root ?? _cacheDirectory,
       _readSecret = readSecret ?? ((key) => _keys.read(key: key)),
       _writeSecret =
           writeSecret ?? ((key, value) => _keys.write(key: key, value: value)),
       _deleteSecret = deleteSecret ?? ((key) => _keys.delete(key: key));

  static const _keys = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
    mOptions: MacOsOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
  );

  static final RegExp _namePattern = RegExp(r'^[a-z]+_[0-9]+$');
  static const _extension = '.bin';

  final Future<Directory> Function() _root;
  final Future<String?> Function(String key) _readSecret;
  final Future<void> Function(String key, String value) _writeSecret;
  final Future<void> Function(String key) _deleteSecret;

  Future<void> _tail = Future.value();

  /// Accounts whose key was deleted, which nothing may write for until they
  /// have a new one.
  final Set<(String, int)> _forgotten = {};

  static Future<Directory> _cacheDirectory() async =>
      Directory('${(await getApplicationCacheDirectory()).path}/chat_cache');

  static String _keyName(String host, int userId) =>
      'chat_cache_key:$host:$userId';

  /// The host is hashed so a directory listing doesn't name the Quarks this
  /// device signs in to.
  Future<Directory> _hostDir(String host) async {
    final name = sha256.convert(utf8.encode(host)).toString().substring(0, 16);
    return Directory('${(await _root()).path}/$name');
  }

  Future<Directory> _userDir(String host, int userId) async =>
      Directory('${(await _hostDir(host)).path}/$userId');

  Future<File> _file(String host, int userId, String name) async {
    if (!_namePattern.hasMatch(name)) {
      throw ArgumentError.value(name, 'name', 'must be <kind>_<id>');
    }
    return File('${(await _userDir(host, userId)).path}/$name$_extension');
  }

  Future<T> _queued<T>(Future<T> Function() call) {
    final result = _tail.then((_) => call());
    _tail = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  @override
  Future<String?> readKey(String host, int userId) =>
      _queued(() => _readSecret(_keyName(host, userId)));

  @override
  Future<void> writeKey(String host, int userId, String value) =>
      _queued(() async {
        await _writeSecret(_keyName(host, userId), value);
        _forgotten.remove((host, userId));
      });

  @override
  Future<Uint8List?> read(String host, int userId, String name) =>
      _queued(() async {
        try {
          final file = await _file(host, userId, name);
          return await file.exists() ? await file.readAsBytes() : null;
        } catch (e) {
          debugPrint('[chat_read_cache_storage_io.dart] read failed: $e');
          return null;
        }
      });

  @override
  Future<void> write(String host, int userId, String name, Uint8List sealed) =>
      _queued(() async {
        if (_forgotten.contains((host, userId))) return;
        try {
          final file = await _file(host, userId, name);
          await file.parent.create(recursive: true);
          final temp = File('${file.path}.tmp');
          await temp.writeAsBytes(sealed, flush: true);
          await temp.rename(file.path);
        } catch (e) {
          debugPrint('[chat_read_cache_storage_io.dart] write failed: $e');
        }
      });

  @override
  Future<void> delete(String host, int userId, String name) =>
      _queued(() async {
        try {
          final file = await _file(host, userId, name);
          for (final f in [file, File('${file.path}.tmp')]) {
            if (await f.exists()) await f.delete();
          }
        } catch (e) {
          debugPrint('[chat_read_cache_storage_io.dart] delete failed: $e');
        }
      });

  @override
  Future<List<ChatReadCacheFile>> list(String host, int userId) =>
      _queued(() async {
        try {
          final dir = await _userDir(host, userId);
          if (!await dir.exists()) return const <ChatReadCacheFile>[];
          final files = <ChatReadCacheFile>[];
          await for (final entity in dir.list()) {
            final name = entity.uri.pathSegments.last;
            if (entity is! File || !name.endsWith(_extension)) continue;
            final stat = await entity.stat();
            files.add((
              name: name.substring(0, name.length - _extension.length),
              bytes: stat.size,
              modified: stat.modified,
            ));
          }
          return files;
        } catch (e) {
          debugPrint('[chat_read_cache_storage_io.dart] list failed: $e');
          return const <ChatReadCacheFile>[];
        }
      });

  @override
  Future<void> forget(String host, int userId) {
    _forgotten.add((host, userId));
    return _queued(() async {
      // The key first: without it the files are unreadable even if deleting
      // them is interrupted.
      try {
        await _deleteSecret(_keyName(host, userId));
      } catch (e) {
        debugPrint('[chat_read_cache_storage_io.dart] key not deleted: $e');
      }
      try {
        final dir = await _userDir(host, userId);
        if (await dir.exists()) await dir.delete(recursive: true);
      } catch (e) {
        debugPrint('[chat_read_cache_storage_io.dart] files not deleted: $e');
      }
    });
  }

  @override
  Future<void> forgetHost(String host) => _queued(() async {
    try {
      final dir = await _hostDir(host);
      if (!await dir.exists()) return;
      await for (final entity in dir.list()) {
        final userId = int.tryParse(
          entity.uri.pathSegments.where((s) => s.isNotEmpty).lastOrNull ?? '',
        );
        if (userId == null) continue;
        _forgotten.add((host, userId));
        try {
          await _deleteSecret(_keyName(host, userId));
        } catch (e) {
          debugPrint('[chat_read_cache_storage_io.dart] key not deleted: $e');
        }
      }
      await dir.delete(recursive: true);
    } catch (e) {
      debugPrint('[chat_read_cache_storage_io.dart] host wipe failed: $e');
    }
  });
}

/// The native store.
final ChatReadCacheStorage chatReadCacheStoragePlatform =
    IoChatReadCacheStorage();
