import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:quark/models/chat_outbox_entry.dart';
import 'package:quark/utils/chat_config.dart';
import 'package:quark/utils/chat_outbox_storage.dart';
import 'package:web/web.dart' as web;

/// The web chat outbox storage (#3702): keeps the sealed outbox, its per-tab
/// random device key, and small sealed offline attachments in `sessionStorage`
/// so queued messages survive reloads while the tab stays open and vanish when
/// the tab closes.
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

  static String _attachmentPrefix(String host, int userId) =>
      'chat_outbox_att:${_hostHash(host)}:$userId:';

  static String _attachmentName(String host, int userId, String attachmentId) =>
      '${_attachmentPrefix(host, userId)}$attachmentId';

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
  Future<int?> availableSpaceBytes() async {
    try {
      final storage = web.window.sessionStorage;
      var used = 0;
      for (var i = 0; i < storage.length; i++) {
        final key = storage.key(i);
        if (key == null || !key.startsWith('chat_outbox_att:')) continue;
        final raw = storage.getItem(key);
        if (raw != null) {
          // Base64 expands 3 bytes into 4 characters.
          used += (raw.length * 3) ~/ 4;
        }
      }
      final remaining = ChatConfig.outboxAttachmentMaxBytesWeb - used;
      return remaining < 0 ? 0 : remaining;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<bool> writeAttachment(
    String host,
    int userId,
    String attachmentId,
    Stream<List<int>> chunks,
  ) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in chunks) {
      if (builder.length + chunk.length >
          ChatConfig.outboxAttachmentMaxBytesWeb) {
        throw const ChatOutboxAttachmentTooLargeException(
          maxBytes: ChatConfig.outboxAttachmentMaxBytesWeb,
          isWebLimit: true,
        );
      }
      builder.add(chunk);
    }
    final bytes = builder.takeBytes();
    try {
      web.window.sessionStorage.setItem(
        _attachmentName(host, userId, attachmentId),
        base64Encode(bytes),
      );
      return true;
    } catch (e) {
      debugPrint('[chat_outbox_storage_web.dart] writeAttachment failed: $e');
      throw const ChatOutboxLowDiskException();
    }
  }

  @override
  Future<int?> attachmentSize(
    String host,
    int userId,
    String attachmentId,
  ) async {
    try {
      final raw = web.window.sessionStorage.getItem(
        _attachmentName(host, userId, attachmentId),
      );
      return raw == null ? null : base64Decode(raw).length;
    } catch (e) {
      debugPrint('[chat_outbox_storage_web.dart] attachmentSize failed: $e');
      return null;
    }
  }

  @override
  Future<Stream<List<int>>?> openAttachment(
    String host,
    int userId,
    String attachmentId, {
    int start = 0,
  }) async {
    try {
      final raw = web.window.sessionStorage.getItem(
        _attachmentName(host, userId, attachmentId),
      );
      if (raw == null) return null;
      final bytes = base64Decode(raw);
      final clampedStart = start.clamp(0, bytes.length);
      return _sliceViews(bytes, clampedStart);
    } catch (e) {
      debugPrint('[chat_outbox_storage_web.dart] openAttachment failed: $e');
      return null;
    }
  }

  static Stream<List<int>> _sliceViews(Uint8List bytes, int start) async* {
    const chunk = ChatConfig.outboxUploadChunkBytes;
    for (var offset = start; offset < bytes.length; offset += chunk) {
      final end = offset + chunk < bytes.length ? offset + chunk : bytes.length;
      yield Uint8List.sublistView(bytes, offset, end);
    }
  }

  @override
  Future<void> deleteAttachment(
    String host,
    int userId,
    String attachmentId,
  ) async {
    try {
      web.window.sessionStorage.removeItem(
        _attachmentName(host, userId, attachmentId),
      );
    } catch (e) {
      debugPrint('[chat_outbox_storage_web.dart] deleteAttachment failed: $e');
    }
  }

  @override
  Future<List<String>> listAttachmentIds(String host, int userId) async {
    try {
      final storage = web.window.sessionStorage;
      final prefix = _attachmentPrefix(host, userId);
      final ids = <String>[];
      for (var i = 0; i < storage.length; i++) {
        final name = storage.key(i);
        if (name != null && name.startsWith(prefix)) {
          ids.add(name.substring(prefix.length));
        }
      }
      return ids;
    } catch (e) {
      debugPrint('[chat_outbox_storage_web.dart] listAttachmentIds failed: $e');
      return const [];
    }
  }

  @override
  Future<void> forget(String host, int userId) async {
    try {
      final storage = web.window.sessionStorage;
      storage.removeItem(_keyName(host, userId));
      storage.removeItem(_dataName(host, userId));
      final prefix = _attachmentPrefix(host, userId);
      final toRemove = <String>[];
      for (var i = 0; i < storage.length; i++) {
        final name = storage.key(i);
        if (name != null && name.startsWith(prefix)) {
          toRemove.add(name);
        }
      }
      for (final name in toRemove) {
        storage.removeItem(name);
      }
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
      final attPrefix = 'chat_outbox_att:$hash:';
      final toRemove = <String>[];
      for (var i = 0; i < storage.length; i++) {
        final name = storage.key(i);
        if (name != null &&
            (name.startsWith(keyPrefix) ||
                name.startsWith(dataPrefix) ||
                name.startsWith(attPrefix))) {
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
