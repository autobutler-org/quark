import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:quark/utils/chat_outbox_storage.dart';

/// The durable chat outbox on native (#3702):
/// `<applicationSupportDirectory>/chat/<sha256(host)[0..16]>/<userId>/outbox.bin`
/// and its 32-byte device key in the platform keystore under
/// `KeychainAccessibility.first_unlock_this_device`.
///
/// `ApplicationSupport` is never silently evicted by the OS under storage
/// pressure, so queued family messages survive restarts and offline gaps. Every
/// write is serialized, flushed to `outbox.bin.tmp`, and atomically renamed
/// into place so a crash mid-write leaves either the old valid file or the new
/// valid file. [forget] deletes the keystore secret first (cryptographic shred)
/// before deleting the file.
class IoChatOutboxStorage implements ChatOutboxStorage {
  /// Builds native storage. Tests may pass a temporary [root] and in-memory
  /// keystore callbacks.
  IoChatOutboxStorage({
    Future<Directory> Function()? root,
    Future<String?> Function(String key)? readSecret,
    Future<void> Function(String key, String value)? writeSecret,
    Future<void> Function(String key)? deleteSecret,
  }) : _root = root ?? _supportDirectory,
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

  final Future<Directory> Function() _root;
  final Future<String?> Function(String key) _readSecret;
  final Future<void> Function(String key, String value) _writeSecret;
  final Future<void> Function(String key) _deleteSecret;

  Future<void> _tail = Future.value();
  final Set<(String, int)> _forgotten = {};

  @override
  bool get isWeb => false;

  static Future<Directory> _supportDirectory() async =>
      Directory('${(await getApplicationSupportDirectory()).path}/chat');

  static String _keyName(String host, int userId) =>
      'chat_outbox_key:$host:$userId';

  static String _hostHash(String host) =>
      sha256.convert(utf8.encode(host)).toString().substring(0, 16);

  Future<Directory> _hostDir(String host) async =>
      Directory('${(await _root()).path}/${_hostHash(host)}');

  Future<File> _file(String host, int userId) async =>
      File('${(await _hostDir(host)).path}/$userId/outbox.bin');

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
  Future<Uint8List?> read(String host, int userId) => _queued(() async {
    try {
      final file = await _file(host, userId);
      return await file.exists() ? await file.readAsBytes() : null;
    } catch (e) {
      debugPrint('[chat_outbox_storage_io.dart] read failed: $e');
      return null;
    }
  });

  @override
  Future<bool> write(String host, int userId, Uint8List sealed) =>
      _queued(() async {
        if (_forgotten.contains((host, userId))) return false;
        try {
          final file = await _file(host, userId);
          await file.parent.create(recursive: true);
          final temp = File('${file.path}.tmp');
          await temp.writeAsBytes(sealed, flush: true);
          await temp.rename(file.path);
          return true;
        } catch (e) {
          debugPrint('[chat_outbox_storage_io.dart] write failed: $e');
          return false;
        }
      });

  @override
  Future<void> forget(String host, int userId) {
    _forgotten.add((host, userId));
    return _queued(() async {
      try {
        await _deleteSecret(_keyName(host, userId));
      } catch (e) {
        debugPrint('[chat_outbox_storage_io.dart] key not deleted: $e');
      }
      try {
        final file = await _file(host, userId);
        for (final f in [file, File('${file.path}.tmp')]) {
          if (await f.exists()) await f.delete();
        }
      } catch (e) {
        debugPrint('[chat_outbox_storage_io.dart] file not deleted: $e');
      }
    });
  }

  @override
  Future<void> forgetHost(String host) => _queued(() async {
    try {
      final dir = await _hostDir(host);
      if (!await dir.exists()) return;
      await for (final entity in dir.list()) {
        final name = entity.uri.pathSegments
            .where((segment) => segment.isNotEmpty)
            .lastOrNull;
        final userId = int.tryParse(name ?? '');
        if (userId != null) {
          _forgotten.add((host, userId));
          try {
            await _deleteSecret(_keyName(host, userId));
          } catch (e) {
            debugPrint(
              '[chat_outbox_storage_io.dart] host key not deleted: $e',
            );
          }
        }
      }
      await dir.delete(recursive: true);
    } catch (e) {
      debugPrint('[chat_outbox_storage_io.dart] host wipe failed: $e');
    }
  });
}

/// The native durable outbox storage.
final ChatOutboxStorage chatOutboxStoragePlatform = IoChatOutboxStorage();
