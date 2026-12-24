import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:quark/utils/chat_outbox_storage.dart';
import 'package:web/web.dart' as web;

/// The web chat outbox storage (#3702): keeps the sealed outbox and its
/// per-tab random device key in `sessionStorage` so queued messages survive
/// reloads while the tab stays open and vanish when the tab closes.
class WebChatOutboxStorage implements ChatOutboxStorage {
  /// Creates web `sessionStorage` outbox storage.
  const WebChatOutboxStorage();

  @override
  bool get isWeb => true;

  static String _hostHash(String host) =>
      sha256.convert(utf8.encode(host)).toString().substring(0, 16);

  static String _keyName(String host, int userId) =>
      'chat_outbox_key:${_hostHash(host)}:$userId';

  static String _dataName(String host, int userId) =>
      'chat_outbox_data:${_hostHash(host)}:$userId';

  @override
  Future<String?> readKey(String host, int userId) async =>
      web.window.sessionStorage.getItem(_keyName(host, userId));

  @override
  Future<void> writeKey(String host, int userId, String value) async {
    web.window.sessionStorage.setItem(_keyName(host, userId), value);
  }

  @override
  Future<Uint8List?> read(String host, int userId) async {
    try {
      final raw = web.window.sessionStorage.getItem(_dataName(host, userId));
      return raw == null ? null : base64Decode(raw);
    } catch (e) {
      debugPrint('[chat_outbox_storage_web.dart] read failed: $e');
      return null;
    }
  }

  @override
  Future<bool> write(String host, int userId, Uint8List sealed) async {
    try {
      web.window.sessionStorage.setItem(
        _dataName(host, userId),
        base64Encode(sealed),
      );
      return true;
    } catch (e) {
      debugPrint('[chat_outbox_storage_web.dart] write failed: $e');
      return false;
    }
  }

  @override
  Future<void> forget(String host, int userId) async {
    try {
      web.window.sessionStorage.removeItem(_keyName(host, userId));
      web.window.sessionStorage.removeItem(_dataName(host, userId));
    } catch (e) {
      debugPrint('[chat_outbox_storage_web.dart] forget failed: $e');
    }
  }

  @override
  Future<void> forgetHost(String host) async {
    try {
      final storage = web.window.sessionStorage;
      final hash = _hostHash(host);
      final keyPrefix = 'chat_outbox_key:$hash:';
      final dataPrefix = 'chat_outbox_data:$hash:';
      final toRemove = <String>[];
      for (var i = 0; i < storage.length; i++) {
        final name = storage.key(i);
        if (name != null &&
            (name.startsWith(keyPrefix) || name.startsWith(dataPrefix))) {
          toRemove.add(name);
        }
      }
      for (final name in toRemove) {
        storage.removeItem(name);
      }
    } catch (e) {
      debugPrint('[chat_outbox_storage_web.dart] forgetHost failed: $e');
    }
  }
}

/// The web `sessionStorage` outbox storage.
const ChatOutboxStorage chatOutboxStoragePlatform = WebChatOutboxStorage();
