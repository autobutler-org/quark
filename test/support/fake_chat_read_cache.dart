import 'package:flutter/foundation.dart';
import 'package:quark/controllers/chat_read_cache_controller.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/utils/chat_read_cache_storage.dart';

import 'fake_search_index.dart';

/// A [ChatReadCacheStorage] in memory, whose maps a test can read and break.
class MemoryChatReadCacheStorage implements ChatReadCacheStorage {
  /// Device keys by `(host, userId)`.
  final Map<(String, int), String> keys = {};

  /// Sealed files by `(host, userId, name)`.
  final Map<(String, int, String), Uint8List> files = {};

  /// When each file was last written, for a test to age.
  final Map<(String, int, String), DateTime> modified = {};

  /// When set, what reading a key throws, as a device without a keyring does.
  Object? keyFails;

  /// What [modified] is stamped with.
  DateTime Function() now = DateTime.now;

  /// The names of the files kept for `(host, userId)`, sorted.
  List<String> names(String host, int userId) => [
    for (final (h, u, name) in files.keys)
      if (h == host && u == userId) name,
  ]..sort();

  @override
  Future<String?> readKey(String host, int userId) async {
    if (keyFails case final e?) throw e;
    return keys[(host, userId)];
  }

  @override
  Future<void> writeKey(String host, int userId, String value) async =>
      keys[(host, userId)] = value;

  @override
  Future<Uint8List?> read(String host, int userId, String name) async =>
      files[(host, userId, name)];

  @override
  Future<void> write(
    String host,
    int userId,
    String name,
    Uint8List sealed,
  ) async {
    files[(host, userId, name)] = sealed;
    modified[(host, userId, name)] = now();
  }

  @override
  Future<void> delete(String host, int userId, String name) async {
    files.remove((host, userId, name));
    modified.remove((host, userId, name));
  }

  @override
  Future<List<ChatReadCacheFile>> list(String host, int userId) async => [
    for (final MapEntry(key: (h, u, name), value: bytes) in files.entries)
      if (h == host && u == userId)
        (
          name: name,
          bytes: bytes.length,
          modified: modified[(h, u, name)] ?? now(),
        ),
  ];

  @override
  Future<void> forget(String host, int userId) async {
    keys.remove((host, userId));
    files.removeWhere((key, _) => key.$1 == host && key.$2 == userId);
  }

  @override
  Future<void> forgetHost(String host) async {
    keys.removeWhere((key, _) => key.$1 == host);
    files.removeWhere((key, _) => key.$1 == host);
  }
}

/// A session a test signs out of by clearing [token].
class FakeChatSession extends ChangeNotifier {
  String? _token = 'session';

  /// The session token, null once signed out.
  String? get token => _token;

  set token(String? next) {
    _token = next;
    notifyListeners();
  }
}

/// A read cache over [storage] for [account], started, and open by the time
/// the returned future completes unless [account] is locked. It writes at
/// once unless [saveDelay] says otherwise.
Future<ChatReadCacheController> openReadCache(
  ChatCrypto crypto,
  FakeChatIdentity account,
  MemoryChatReadCacheStorage storage, {
  int userId = 7,
  FakeChatSession? session,
  DateTime Function()? now,
  Duration saveDelay = Duration.zero,
  int maxBytes = 1 << 20,
}) async {
  final signedIn = session ?? FakeChatSession();
  final cache = ChatReadCacheController(
    storage: storage,
    identity: () => account.identity,
    host: () => account.host,
    userId: () => userId,
    crypto: () => crypto,
    keyChanges: account,
    sessionChanges: signedIn,
    sessionToken: () => signedIn.token,
    now: now,
    saveDelay: saveDelay,
    maxBytes: maxBytes,
  )..start();
  await pumpEventQueue();
  return cache;
}
