import 'dart:typed_data';

import 'package:quark/utils/chat_outbox_storage.dart';

/// An in-memory [ChatOutboxStorage] for deterministic outbox tests.
///
/// [freeBytes] is what [availableSpaceBytes] reports; null means unknown.
class MemoryOutboxStorage implements ChatOutboxStorage {
  MemoryOutboxStorage({this.freeBytes});

  @override
  bool get isWeb => false;

  int? freeBytes;
  final Map<(String, int), String> keys = {};
  final Map<(String, int), Uint8List> data = {};
  final Map<(String, int, String), Uint8List> attachments = {};
  final List<String> forgotten = [];

  @override
  Future<String?> readKey(String host, int userId) async =>
      keys[(host, userId)];

  @override
  Future<void> writeKey(String host, int userId, String value) async {
    keys[(host, userId)] = value;
  }

  @override
  Future<Uint8List?> read(String host, int userId) async =>
      data[(host, userId)];

  @override
  Future<bool> write(String host, int userId, Uint8List sealed) async {
    data[(host, userId)] = Uint8List.fromList(sealed);
    return true;
  }

  @override
  Future<int?> availableSpaceBytes() async => freeBytes;

  @override
  Future<bool> writeAttachment(
    String host,
    int userId,
    String attachmentId,
    Stream<List<int>> chunks,
  ) async {
    final builder = BytesBuilder();
    await for (final chunk in chunks) {
      builder.add(chunk);
    }
    attachments[(host, userId, attachmentId)] = builder.takeBytes();
    return true;
  }

  @override
  Future<int?> attachmentSize(
    String host,
    int userId,
    String attachmentId,
  ) async => attachments[(host, userId, attachmentId)]?.length;

  @override
  Future<Stream<List<int>>?> openAttachment(
    String host,
    int userId,
    String attachmentId, {
    int start = 0,
  }) async {
    final bytes = attachments[(host, userId, attachmentId)];
    if (bytes == null) return null;
    final clamped = start.clamp(0, bytes.length);
    return Stream.value(bytes.sublist(clamped));
  }

  @override
  Future<void> deleteAttachment(
    String host,
    int userId,
    String attachmentId,
  ) async {
    attachments.remove((host, userId, attachmentId));
  }

  @override
  Future<List<String>> listAttachmentIds(String host, int userId) async => [
    for (final key in attachments.keys)
      if (key.$1 == host && key.$2 == userId) key.$3,
  ];

  @override
  Future<void> forget(String host, int userId) async {
    forgotten.add('$host:$userId');
    keys.remove((host, userId));
    data.remove((host, userId));
    attachments.removeWhere((k, _) => k.$1 == host && k.$2 == userId);
  }

  @override
  Future<void> forgetHost(String host) async {
    keys.removeWhere((k, _) => k.$1 == host);
    data.removeWhere((k, _) => k.$1 == host);
    attachments.removeWhere((k, _) => k.$1 == host);
  }
}
