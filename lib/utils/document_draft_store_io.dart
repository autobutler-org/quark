import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:quark/models/document_draft.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/services/document_draft_codec.dart';
import 'package:quark/utils/backup_exclusion.dart' as backup_exclusion;
import 'package:quark/utils/document_draft_config.dart';
import 'package:quark/utils/document_draft_store.dart';
import 'package:sodium/sodium_sumo.dart';

/// Drafts on phones and desktops (#5390):
/// `<applicationSupportDirectory>/document_drafts/<host>/<account>/<id>.draft`,
/// every part of it a hash, each file sealed by [DocumentDraftCodec] under the
/// account's device key in the platform keystore.
///
/// Calls are serialized. A write goes to `<id>.draft.tmp` and is renamed into
/// place, so a crash leaves the old draft or the new one. A file's modified
/// time is when its draft was written, which lets [sweep] work without a key.
class IoDocumentDraftStore implements DocumentDraftStore {
  /// Builds the native store. Tests may pass a temporary [root], in-memory
  /// keystore callbacks, and their own clock.
  IoDocumentDraftStore({
    Future<Directory> Function()? root,
    Future<String?> Function(String key)? readSecret,
    Future<void> Function(String key, String value)? writeSecret,
    Future<void> Function(String key)? deleteSecret,
    Future<void> Function(String path)? excludeFromBackup,
    Future<SodiumSumo> Function()? sodium,
    DateTime Function() now = DateTime.now,
  }) : _root = root ?? _supportDirectory,
       _readSecret = readSecret ?? ((key) => _keys.read(key: key)),
       _writeSecret =
           writeSecret ?? ((key, value) => _keys.write(key: key, value: value)),
       _deleteSecret = deleteSecret ?? ((key) => _keys.delete(key: key)),
       _excludeFromBackup =
           excludeFromBackup ?? backup_exclusion.excludeFromBackup,
       _sodium = sodium ?? (() async => (await AccountCrypto.load()).sodium),
       _now = now;

  static const _keys = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
    mOptions: MacOsOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
  );

  static const _extension = '.draft';

  final Future<Directory> Function() _root;
  final Future<String?> Function(String key) _readSecret;
  final Future<void> Function(String key, String value) _writeSecret;
  final Future<void> Function(String key) _deleteSecret;
  final Future<void> Function(String path) _excludeFromBackup;
  final Future<SodiumSumo> Function() _sodium;
  final DateTime Function() _now;

  Future<void> _tail = Future.value();
  final DocumentDraftWriters _writers = DocumentDraftWriters();

  /// Device keys already read, by [_keyName], so a keystore that stops
  /// answering can't leave a saved document's draft behind.
  final Map<String, Uint8List> _loadedKeys = {};

  static Future<Directory> _supportDirectory() async => Directory(
    '${(await getApplicationSupportDirectory()).path}'
    '/${DocumentDraftConfig.directoryName}',
  );

  static String _keyName(String hostId, String accountId) =>
      'document_draft_key:$hostId:$accountId';

  static String _nameOf(FileSystemEntity entity) =>
      entity.uri.pathSegments.lastWhere((segment) => segment.isNotEmpty);

  Future<Directory> _hostDir(String hostId) async =>
      Directory('${(await _root()).path}/$hostId');

  Future<File> _file(String hostId, String accountId, String id) async =>
      File('${(await _hostDir(hostId)).path}/$accountId/$id$_extension');

  /// Runs [call] after every earlier one, answering [orElse] if it throws.
  Future<T> _queued<T>(String action, T orElse, Future<T> Function() call) {
    final result = _tail.then((_) async {
      try {
        return await call();
      } catch (e) {
        debugPrint('[document_draft_store_io.dart] $action failed: $e');
        return orElse;
      }
    });
    _tail = result;
    return result;
  }

  /// The account's device key, or null when it has none. Throws when the
  /// keystore can't be read.
  Future<Uint8List?> _deviceKey(String hostId, String accountId) async {
    final name = _keyName(hostId, accountId);
    if (_loadedKeys[name] case final loaded?) return loaded;
    final stored = await _readSecret(name);
    if (stored == null) return null;
    final Uint8List key;
    try {
      key = base64Decode(stored);
    } on FormatException {
      return null;
    }
    if (key.length != DocumentDraftCodec.deviceKeyBytes) return null;
    return _loadedKeys[name] = key;
  }

  @override
  Future<bool> write(String host, String account, DocumentDraft draft) =>
      _queued('write', false, () async {
        if (!_writers.allows(host, account) ||
            draft.bytes.length > DocumentDraftConfig.maxDraftBytes) {
          return false;
        }
        final file = await _put(
          DocumentDraftCodec.scopeId(host),
          DocumentDraftCodec.scopeId(account),
          draft,
        );
        try {
          await _prune(keep: file.path);
        } catch (e) {
          debugPrint('[document_draft_store_io.dart] sweep failed: $e');
        }
        return true;
      });

  Future<File> _put(
    String hostId,
    String accountId,
    DocumentDraft draft,
  ) async {
    final sodium = await _sodium();
    final root = await _root();
    if (!await root.exists()) {
      await root.create(recursive: true);
      await _excludeFromBackup(root.path);
    }
    // The folder comes before the key: erasing a Quark finds its keys by
    // listing the folders.
    await Directory('${root.path}/$hostId/$accountId').create(recursive: true);
    var key = await _deviceKey(hostId, accountId);
    if (key == null) {
      key = sodium.randombytes.buf(DocumentDraftCodec.deviceKeyBytes);
      final name = _keyName(hostId, accountId);
      await _writeSecret(name, base64Encode(key));
      _loadedKeys[name] = key;
    }
    final file = await _file(
      hostId,
      accountId,
      DocumentDraftCodec.draftId(key, draft.path, draft.serial),
    );
    final temp = File('${file.path}.tmp');
    await temp.writeAsBytes(
      DocumentDraftCodec.seal(
        sodium,
        key,
        hostId: hostId,
        accountId: accountId,
        draft: draft,
      ),
      flush: true,
    );
    await temp.setLastModified(draft.writtenAt);
    return temp.rename(file.path);
  }

  @override
  Future<DocumentDraft?> read(
    String host,
    String account, {
    required String path,
    String? serial,
  }) => _queued('read', null, () async {
    final hostId = DocumentDraftCodec.scopeId(host);
    final accountId = DocumentDraftCodec.scopeId(account);
    final key = await _deviceKey(hostId, accountId);
    if (key == null) return null;
    final file = await _file(
      hostId,
      accountId,
      DocumentDraftCodec.draftId(key, path, serial),
    );
    if (!await file.exists()) return null;
    final draft = await _open(await _sodium(), key, hostId, accountId, file);
    if (draft == null || draft.writtenAt.isBefore(_oldestKept)) {
      await file.delete();
      return null;
    }
    return draft;
  });

  /// The draft in [file], or null when it is damaged. Throws when the file
  /// can't be read.
  Future<DocumentDraft?> _open(
    SodiumSumo sodium,
    Uint8List key,
    String hostId,
    String accountId,
    File file,
  ) async {
    final sealed = await file.readAsBytes();
    try {
      return DocumentDraftCodec.open(
        sodium,
        key,
        hostId: hostId,
        accountId: accountId,
        id: _nameOf(file).replaceFirst(_extension, ''),
        sealed: sealed,
      );
    } catch (e) {
      // Only the type: a decoding error quotes what it could not decode.
      debugPrint(
        '[document_draft_store_io.dart] draft unreadable: ${e.runtimeType}',
      );
      return null;
    }
  }

  @override
  Future<bool> remove(
    String host,
    String account, {
    required String path,
    String? serial,
  }) => _queued('remove', false, () async {
    final hostId = DocumentDraftCodec.scopeId(host);
    final accountId = DocumentDraftCodec.scopeId(account);
    final key = await _deviceKey(hostId, accountId);
    if (key == null) return true;
    final file = await _file(
      hostId,
      accountId,
      DocumentDraftCodec.draftId(key, path, serial),
    );
    if (await file.exists()) await file.delete();
    return true;
  });

  @override
  Future<void> openAccount(String host, String account) =>
      _queued('sign-in', null, () async {
        _writers.open(host, account);
        await _erase(
          DocumentDraftCodec.scopeId(host),
          except: DocumentDraftCodec.scopeId(account),
        );
      });

  @override
  Future<void> forgetAccount(String host, String account) {
    _writers.close(host, account);
    return _queued('forget account', null, () async {
      _writers.close(host, account);
      await _eraseAccount(
        DocumentDraftCodec.scopeId(host),
        DocumentDraftCodec.scopeId(account),
      );
    });
  }

  @override
  Future<void> forgetHost(String host) {
    _writers.closeHost(host);
    return _queued('forget host', null, () async {
      _writers.closeHost(host);
      await _erase(DocumentDraftCodec.scopeId(host));
    });
  }

  /// Erases every account's drafts on [hostId] but [except]'s.
  Future<void> _erase(String hostId, {String? except}) async {
    final dir = await _hostDir(hostId);
    if (!await dir.exists()) return;
    for (final folder in await dir.list().toList()) {
      final accountId = _nameOf(folder);
      if (accountId != except) await _eraseAccount(hostId, accountId);
    }
  }

  /// Deletes the key first, so a crash or a failed delete leaves only bytes
  /// nothing can open.
  Future<void> _eraseAccount(String hostId, String accountId) async {
    final name = _keyName(hostId, accountId);
    _loadedKeys.remove(name);
    try {
      await _deleteSecret(name);
    } catch (e) {
      debugPrint('[document_draft_store_io.dart] key not deleted: $e');
    }
    try {
      final dir = Directory('${(await _hostDir(hostId)).path}/$accountId');
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (e) {
      debugPrint('[document_draft_store_io.dart] drafts not deleted: $e');
    }
  }

  @override
  Future<void> moveHost(String from, String to) async {
    if (from == to) return;
    await _queued('move', null, () async {
      _writers.move(from, to);
      final fromId = DocumentDraftCodec.scopeId(from);
      final toId = DocumentDraftCodec.scopeId(to);
      try {
        for (final file in await _draftFiles(within: fromId)) {
          if (!_nameOf(file).endsWith(_extension)) continue;
          final accountId = _nameOf(file.parent);
          final key = await _deviceKey(fromId, accountId);
          final draft = key == null
              ? null
              : await _open(await _sodium(), key, fromId, accountId, file);
          if (draft != null) await _put(toId, accountId, draft);
        }
      } finally {
        await _erase(fromId);
      }
    });
  }

  @override
  Future<void> sweep() => _queued('sweep', null, _prune);

  DateTime get _oldestKept => _now().subtract(DocumentDraftConfig.maxAge);

  /// Every file kept for drafts, or only the Quark [within]'s.
  Future<List<File>> _draftFiles({String? within}) async {
    final root = await _root();
    final dir = within == null ? root : await _hostDir(within);
    if (!await dir.exists()) return const [];
    return [
      await for (final entity in dir.list(recursive: true, followLinks: false))
        if (entity is File) entity,
    ];
  }

  Future<void> _prune({String? keep}) async {
    final kept = <({File file, DateTime modified, int size})>[];
    for (final file in await _draftFiles()) {
      final stat = await file.stat();
      if (!_nameOf(file).endsWith(_extension) ||
          stat.modified.isBefore(_oldestKept)) {
        await file.delete();
      } else {
        kept.add((file: file, modified: stat.modified, size: stat.size));
      }
    }
    var total = kept.fold(0, (sum, draft) => sum + draft.size);
    kept.sort((a, b) => a.modified.compareTo(b.modified));
    for (final draft in kept) {
      if (total <= DocumentDraftConfig.maxTotalBytes) return;
      if (draft.file.path == keep) continue;
      await draft.file.delete();
      total -= draft.size;
    }
  }
}

/// The native draft store.
final DocumentDraftStore documentDraftStorePlatform = IoDocumentDraftStore();
