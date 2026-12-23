import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:quark/utils/chat_search_storage.dart';

/// The chat search index on native: `chat_search/<hash of the host>.bin`
/// under the app's cache directory, and its key in the platform keystore.
///
/// The cache directory is left out of iCloud and Android backups, so the
/// sealed file stays on the device it was made on. The system may clear it
/// when space runs short; the index fills again as messages are read. The key
/// is kept for this device only, so a restored backup doesn't carry it.
///
/// File calls are queued behind one another, so a [forget] issued after a
/// [write] always wins.
class IoChatSearchStorage implements ChatSearchStorage {
  /// [root] is the directory the files live in; a test passes a temporary
  /// one.
  IoChatSearchStorage({Future<Directory> Function()? root})
    : _root = root ?? _cacheDirectory;

  static const _keys = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
    mOptions: MacOsOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
  );

  final Future<Directory> Function() _root;
  Future<void> _tail = Future.value();

  /// Hosts whose key was deleted, which nothing may write for until they have
  /// a new one.
  final Set<String> _forgotten = {};

  static Future<Directory> _cacheDirectory() async =>
      Directory('${(await getApplicationCacheDirectory()).path}/chat_search');

  static String _keyName(String host) => 'chat_search_key:$host';

  /// The host is hashed so a directory listing doesn't name the Quarks this
  /// device signs in to.
  Future<File> _file(String host) async {
    final name = sha256.convert(utf8.encode(host)).toString().substring(0, 16);
    return File('${(await _root()).path}/$name.bin');
  }

  Future<T> _queued<T>(Future<T> Function() call) {
    final result = _tail.then((_) => call());
    _tail = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  @override
  Future<String?> readKey(String host) =>
      _queued(() => _keys.read(key: _keyName(host)));

  @override
  Future<void> writeKey(String host, String value) => _queued(() async {
    await _keys.write(key: _keyName(host), value: value);
    _forgotten.remove(host);
  });

  @override
  Future<Uint8List?> read(String host) => _queued(() async {
    try {
      final file = await _file(host);
      return await file.exists() ? await file.readAsBytes() : null;
    } catch (e) {
      debugPrint('[chat_search_storage_io.dart] read failed: $e');
      return null;
    }
  });

  @override
  Future<void> write(String host, Uint8List sealed) => _queued(() async {
    if (_forgotten.contains(host)) return;
    try {
      final file = await _file(host);
      await file.parent.create(recursive: true);
      // Renamed into place, so a launch never reads half a file.
      final temp = File('${file.path}.tmp');
      await temp.writeAsBytes(sealed, flush: true);
      await temp.rename(file.path);
    } catch (e) {
      debugPrint('[chat_search_storage_io.dart] write failed: $e');
    }
  });

  @override
  Future<void> forget(String host) {
    _forgotten.add(host);
    return _queued(() async {
      try {
        await _keys.delete(key: _keyName(host));
      } catch (e) {
        debugPrint('[chat_search_storage_io.dart] key not deleted: $e');
      }
      try {
        final file = await _file(host);
        for (final f in [file, File('${file.path}.tmp')]) {
          if (await f.exists()) await f.delete();
        }
      } catch (e) {
        debugPrint('[chat_search_storage_io.dart] file not deleted: $e');
      }
    });
  }
}

/// The native store.
final ChatSearchStorage chatSearchStoragePlatform = IoChatSearchStorage();
