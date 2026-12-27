import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:quark/models/chat_outbox_entry.dart';
import 'package:quark/utils/chat_outbox_storage.dart';
import 'package:quark/utils/mac_keychain.dart';

/// The durable chat outbox on native (#3702):
/// `<applicationSupportDirectory>/chat/<sha256(host)[0..16]>/<userId>/outbox.bin`,
/// staged sealed attachment files under `attachments/<attachmentId>.bin`, and
/// its 32-byte device key in the platform keystore under
/// `KeychainAccessibility.first_unlock_this_device`.
///
/// `ApplicationSupport` is never silently evicted by the OS under storage
/// pressure, so queued family messages and attachments survive restarts and
/// offline gaps. Every write is serialized, flushed to `<file>.tmp`, and
/// atomically renamed into place so a crash mid-write leaves either the old
/// valid file or the new valid file. [forget] deletes the keystore secret first
/// (cryptographic shred) before deleting the outbox and attachment files.
class IoChatOutboxStorage implements ChatOutboxStorage {
  /// Builds native storage. Tests may pass a temporary [root], in-memory
  /// keystore callbacks, and a custom [queryFreeSpace] callback.
  IoChatOutboxStorage({
    Future<Directory> Function()? root,
    Future<String?> Function(String key)? readSecret,
    Future<void> Function(String key, String value)? writeSecret,
    Future<void> Function(String key)? deleteSecret,
    Future<int?> Function(String path)? queryFreeSpace,
  }) : _root = root ?? _supportDirectory,
       _readSecret = readSecret ?? ((key) => _keys.read(key: key)),
       _writeSecret =
           writeSecret ?? ((key, value) => _keys.write(key: key, value: value)),
       _deleteSecret = deleteSecret ?? ((key) => _keys.delete(key: key)),
       _queryFreeSpace = queryFreeSpace ?? _defaultQueryFreeSpace;

  static const _keys = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
    mOptions: macKeychain,
  );

  static final RegExp _attachmentIdPattern = RegExp(r'^[0-9a-f]{64}$');

  final Future<Directory> Function() _root;
  final Future<String?> Function(String key) _readSecret;
  final Future<void> Function(String key, String value) _writeSecret;
  final Future<void> Function(String key) _deleteSecret;
  final Future<int?> Function(String path) _queryFreeSpace;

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

  Future<Directory> _userDir(String host, int userId) async =>
      Directory('${(await _hostDir(host)).path}/$userId');

  Future<File> _file(String host, int userId) async =>
      File('${(await _userDir(host, userId)).path}/outbox.bin');

  Future<Directory> _attachmentsDir(String host, int userId) async =>
      Directory('${(await _userDir(host, userId)).path}/attachments');

  Future<File> _attachmentFile(
    String host,
    int userId,
    String attachmentId,
  ) async {
    if (!_attachmentIdPattern.hasMatch(attachmentId)) {
      throw ArgumentError.value(
        attachmentId,
        'attachmentId',
        'must be 64 lowercase hex characters',
      );
    }
    return File(
      '${(await _attachmentsDir(host, userId)).path}/$attachmentId.bin',
    );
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
  Future<int?> availableSpaceBytes() async {
    try {
      final dir = await _root();
      await dir.create(recursive: true);
      return await _queryFreeSpace(dir.path);
    } catch (e) {
      debugPrint('[chat_outbox_storage_io.dart] free space check failed: $e');
      return null;
    }
  }

  @override
  Future<bool> writeAttachment(
    String host,
    int userId,
    String attachmentId,
    Stream<List<int>> chunks,
  ) => _queued(() async {
    if (_forgotten.contains((host, userId))) return false;
    final file = await _attachmentFile(host, userId, attachmentId);
    final temp = File('${file.path}.tmp');
    IOSink? sink;
    try {
      await file.parent.create(recursive: true);
      sink = temp.openWrite();
      await for (final chunk in chunks) {
        if (chunk.isNotEmpty) {
          sink.add(chunk);
        }
      }
      await sink.flush();
      await sink.close();
      sink = null;
      await temp.rename(file.path);
      return true;
    } on FileSystemException catch (e) {
      await _cleanupTemp(sink, temp);
      if (_isNoSpaceError(e)) {
        throw const ChatOutboxLowDiskException();
      }
      debugPrint('[chat_outbox_storage_io.dart] writeAttachment failed: $e');
      return false;
    } catch (e) {
      await _cleanupTemp(sink, temp);
      rethrow;
    }
  });

  @override
  Future<int?> attachmentSize(String host, int userId, String attachmentId) =>
      _queued(() async {
        try {
          final file = await _attachmentFile(host, userId, attachmentId);
          if (!await file.exists()) return null;
          return await file.length();
        } catch (e) {
          debugPrint('[chat_outbox_storage_io.dart] attachmentSize failed: $e');
          return null;
        }
      });

  @override
  Future<Stream<List<int>>?> openAttachment(
    String host,
    int userId,
    String attachmentId, {
    int start = 0,
  }) => _queued(() async {
    try {
      final file = await _attachmentFile(host, userId, attachmentId);
      if (!await file.exists()) return null;
      final length = await file.length();
      final clampedStart = start.clamp(0, length);
      return file.openRead(clampedStart);
    } catch (e) {
      debugPrint('[chat_outbox_storage_io.dart] openAttachment failed: $e');
      return null;
    }
  });

  @override
  Future<void> deleteAttachment(String host, int userId, String attachmentId) =>
      _queued(() async {
        try {
          final file = await _attachmentFile(host, userId, attachmentId);
          for (final f in [file, File('${file.path}.tmp')]) {
            if (await f.exists()) await f.delete();
          }
        } catch (e) {
          debugPrint(
            '[chat_outbox_storage_io.dart] deleteAttachment failed: $e',
          );
        }
      });

  @override
  Future<List<String>> listAttachmentIds(String host, int userId) =>
      _queued(() async {
        try {
          final dir = await _attachmentsDir(host, userId);
          if (!await dir.exists()) return const [];
          final ids = <String>[];
          await for (final entity in dir.list()) {
            if (entity is! File) continue;
            final name = entity.uri.pathSegments
                .where((segment) => segment.isNotEmpty)
                .lastOrNull;
            if (name == null || !name.endsWith('.bin')) continue;
            final id = name.substring(0, name.length - 4);
            if (_attachmentIdPattern.hasMatch(id)) {
              ids.add(id);
            }
          }
          return ids;
        } catch (e) {
          debugPrint(
            '[chat_outbox_storage_io.dart] listAttachmentIds failed: $e',
          );
          return const [];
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
        final attachments = await _attachmentsDir(host, userId);
        if (await attachments.exists()) {
          await attachments.delete(recursive: true);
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

  static Future<void> _cleanupTemp(IOSink? sink, File temp) async {
    try {
      await sink?.close();
    } catch (_) {}
    try {
      if (await temp.exists()) await temp.delete();
    } catch (_) {}
  }

  static bool _isNoSpaceError(FileSystemException error) {
    final code = error.osError?.errorCode;
    // Out-of-space OS error code (28 on POSIX, 112 on Windows).
    return code == 28 || code == 112;
  }

  /// Queries available free bytes on the filesystem containing [path], from
  /// the Win32 API on Windows and POSIX `df -kP` on the other platforms where
  /// `Process.run` is permitted (Linux, macOS, Android). Returns null
  /// gracefully where unavailable (for example iOS sandboxes), in which case
  /// writes still detect out-of-space errors.
  static Future<int?> _defaultQueryFreeSpace(String path) async {
    if (Platform.isIOS) return null;
    try {
      if (Platform.isWindows) return _windowsFreeSpace(path);
      final result = await Process.run('df', ['-kP', path]);
      if (result.exitCode != 0) return null;
      return parseDfAvailableBytes(result.stdout.toString());
    } catch (_) {
      return null;
    }
  }

  /// The bytes this account may still write to the volume holding the existing
  /// directory [path], or null when Windows will not say.
  static int? _windowsFreeSpace(String path) => using((arena) {
    final getDiskFreeSpaceEx = DynamicLibrary.open('kernel32.dll')
        .lookupFunction<
          Int32 Function(
            Pointer<Utf16>,
            Pointer<Uint64>,
            Pointer<Uint64>,
            Pointer<Uint64>,
          ),
          int Function(
            Pointer<Utf16>,
            Pointer<Uint64>,
            Pointer<Uint64>,
            Pointer<Uint64>,
          )
        >('GetDiskFreeSpaceExW');
    final available = arena<Uint64>();
    final succeeded = getDiskFreeSpaceEx(
      path.toNativeUtf16(allocator: arena),
      available,
      nullptr,
      nullptr,
    );
    return succeeded == 0 ? null : available.value;
  });

  /// Parses the `Available` 1024-byte block count from POSIX `df -kP` output.
  @visibleForTesting
  static int? parseDfAvailableBytes(String output) {
    final lines = output
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    if (lines.length < 2) return null;
    final columns = lines.last.split(RegExp(r'\s+'));
    // POSIX `df -kP` columns: Filesystem 1024-blocks Used Available Capacity Mounted
    if (columns.length < 4) return null;
    final kib = int.tryParse(columns[3]);
    if (kib == null || kib < 0) return null;
    return kib * 1024;
  }
}

/// The native durable outbox storage.
final ChatOutboxStorage chatOutboxStoragePlatform = IoChatOutboxStorage();
