// cspell:ignore onblocked onclose onupgradeneeded readwrite
import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/foundation.dart';
import 'package:web/web.dart' as web;

const _dbName = 'quark_session_keys';
const _dbVersion = 1;
const _keysStore = 'keys';
const _entriesStore = 'entries';
const _wrapKeyId = 'wrap_v1';

web.IDBDatabase? _cachedDb;
Future<void> _tail = Future.value();

Future<T> _queued<T>(Future<T> Function() action) {
  final next = _tail.then((_) => action());
  _tail = next.then<void>((_) {}, onError: (_) {});
  return next;
}

bool get _hasSubtle {
  try {
    return (web.window.crypto as JSObject)['subtle'] != null;
  } catch (_) {
    return false;
  }
}

Future<web.IDBDatabase?> _openDb() async {
  if (_cachedDb case final open?) return open;
  try {
    if ((web.window as JSObject)['indexedDB'] == null) return null;
    final completer = Completer<web.IDBDatabase>();
    final req = web.window.indexedDB.open(_dbName, _dbVersion);
    req.onupgradeneeded = ((web.IDBVersionChangeEvent _) {
      final db = req.result! as web.IDBDatabase;
      final names = db.objectStoreNames;
      if (!names.contains(_keysStore)) {
        db.createObjectStore(_keysStore);
      }
      if (!names.contains(_entriesStore)) {
        db.createObjectStore(_entriesStore);
      }
    }).toJS;
    req.onsuccess = ((web.Event _) {
      final db = req.result! as web.IDBDatabase;
      db.onversionchange = ((web.Event _) {
        db.close();
        if (identical(_cachedDb, db)) _cachedDb = null;
      }).toJS;
      db.onclose = ((web.Event _) {
        if (identical(_cachedDb, db)) _cachedDb = null;
      }).toJS;
      _cachedDb = db;
      completer.complete(db);
    }).toJS;
    req.onerror = ((web.Event _) {
      completer.completeError(
        StateError('IndexedDB open failed: ${req.error?.message}'),
      );
    }).toJS;
    req.onblocked = ((web.Event _) {
      completer.completeError(StateError('IndexedDB open blocked'));
    }).toJS;
    return await completer.future;
  } catch (e) {
    debugPrint('[session_key_cache_web.dart] IndexedDB unavailable: $e');
    return null;
  }
}

Future<JSAny?> _idbGet(web.IDBDatabase db, String storeName, String key) {
  final completer = Completer<JSAny?>();
  final tx = db.transaction(storeName.toJS, 'readonly');
  final req = tx.objectStore(storeName).get(key.toJS);
  req.onsuccess = ((web.Event _) {
    completer.complete(req.result);
  }).toJS;
  req.onerror = ((web.Event _) {
    completer.completeError(
      StateError('IndexedDB read failed: ${req.error?.message}'),
    );
  }).toJS;
  return completer.future;
}

Future<void> _idbPut(
  web.IDBDatabase db,
  String storeName,
  String key,
  JSAny value,
) {
  final completer = Completer<void>();
  final tx = db.transaction(storeName.toJS, 'readwrite');
  tx.oncomplete = ((web.Event _) {
    if (!completer.isCompleted) completer.complete();
  }).toJS;
  tx.onerror = ((web.Event _) {
    if (!completer.isCompleted) {
      completer.completeError(
        StateError('IndexedDB write failed: ${tx.error?.message}'),
      );
    }
  }).toJS;
  tx.onabort = ((web.Event _) {
    if (!completer.isCompleted) {
      completer.completeError(StateError('IndexedDB write aborted'));
    }
  }).toJS;
  tx.objectStore(storeName).put(value, key.toJS);
  return completer.future;
}

/// Loads or atomically initializes the non-extractable AES-256-GCM wrapping
/// [web.CryptoKey] shared across tabs for this browser origin (#6119).
Future<web.CryptoKey?> _ensureWrappingKey(web.IDBDatabase db) async {
  if (!_hasSubtle) return null;
  try {
    final existing = await _idbGet(db, _keysStore, _wrapKeyId);
    if (existing != null) return existing as web.CryptoKey;

    final generated =
        (await web.window.crypto.subtle
                .generateKey(
                  {'name': 'AES-GCM', 'length': 256}.jsify()!,
                  false,
                  ['encrypt'.toJS, 'decrypt'.toJS].toJS,
                )
                .toDart)!
            as web.CryptoKey;

    final completer = Completer<web.CryptoKey>();
    web.CryptoKey? chosen;
    final tx = db.transaction(_keysStore.toJS, 'readwrite');
    tx.oncomplete = ((web.Event _) {
      if (!completer.isCompleted) completer.complete(chosen ?? generated);
    }).toJS;
    tx.onerror = ((web.Event _) {
      if (!completer.isCompleted) {
        completer.completeError(
          StateError('Wrapping key store failed: ${tx.error?.message}'),
        );
      }
    }).toJS;
    tx.onabort = ((web.Event _) {
      if (!completer.isCompleted) {
        completer.completeError(StateError('Wrapping key store aborted'));
      }
    }).toJS;
    final store = tx.objectStore(_keysStore);
    final check = store.get(_wrapKeyId.toJS);
    check.onsuccess = ((web.Event _) {
      final current = check.result;
      if (current != null) {
        chosen = current as web.CryptoKey;
      } else {
        chosen = generated;
        store.put(generated, _wrapKeyId.toJS);
      }
    }).toJS;
    return await completer.future;
  } catch (e) {
    debugPrint('[session_key_cache_web.dart] WebCrypto key unavailable: $e');
    return null;
  }
}

Uint8List? _asBytes(JSAny? raw) {
  if (raw == null) return null;
  if (raw.isA<JSUint8Array>()) return (raw as JSUint8Array).toDart;
  if (raw.isA<JSArrayBuffer>()) {
    return (raw as JSArrayBuffer).toDart.asUint8List();
  }
  return null;
}

Future<void> _writeToDb(web.IDBDatabase db, String key, String value) async {
  final wrapKey = await _ensureWrappingKey(db);
  if (wrapKey != null) {
    final iv = Uint8List(12);
    web.window.crypto.getRandomValues(iv.toJS);
    final plain = Uint8List.fromList(utf8.encode(value));
    try {
      final encrypted = await web.window.crypto.subtle
          .encrypt(
            {'name': 'AES-GCM', 'iv': iv.toJS}.jsify()!,
            wrapKey,
            plain.toJS,
          )
          .toDart;
      final ct = (encrypted! as JSArrayBuffer).toDart.asUint8List();
      final record = JSObject()
        ..setProperty('iv'.toJS, iv.toJS)
        ..setProperty('ct'.toJS, ct.toJS);
      await _idbPut(db, _entriesStore, key, record);
      return;
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }
  final fallbackRecord = JSObject()..setProperty('plain'.toJS, value.toJS);
  await _idbPut(db, _entriesStore, key, fallbackRecord);
}

Future<void> _deleteFromDb(web.IDBDatabase db, String key) {
  final completer = Completer<void>();
  final stores = [_entriesStore.toJS, _keysStore.toJS].toJS;
  final tx = db.transaction(stores, 'readwrite');
  tx.oncomplete = ((web.Event _) {
    if (!completer.isCompleted) completer.complete();
  }).toJS;
  tx.onerror = ((web.Event _) {
    if (!completer.isCompleted) {
      completer.completeError(
        StateError('IndexedDB delete failed: ${tx.error?.message}'),
      );
    }
  }).toJS;
  tx.onabort = ((web.Event _) {
    if (!completer.isCompleted) {
      completer.completeError(StateError('IndexedDB delete aborted'));
    }
  }).toJS;
  final entries = tx.objectStore(_entriesStore);
  final keys = tx.objectStore(_keysStore);
  entries.delete(key.toJS);
  final countReq = entries.count();
  countReq.onsuccess = ((web.Event _) {
    final remaining = (countReq.result as JSNumber?)?.toDartInt ?? 1;
    if (remaining == 0) {
      keys.delete(_wrapKeyId.toJS);
    }
  }).toJS;
  return completer.future;
}

String? _readSessionStorage(String key) {
  try {
    return web.window.sessionStorage.getItem(key);
  } catch (_) {
    return null;
  }
}

void _writeSessionStorage(String key, String value) {
  try {
    web.window.sessionStorage.setItem(key, value);
  } catch (_) {
    // Best-effort fallback when IndexedDB is blocked.
  }
}

void _deleteSessionStorage(String key) {
  try {
    web.window.sessionStorage.removeItem(key);
  } catch (_) {
    // Best-effort cleanup.
  }
}

/// Reads [key] from IndexedDB, decrypting with the origin's non-extractable
/// WebCrypto `AES-GCM` wrapping key (#6119). Transparently migrates any
/// pre-existing `sessionStorage` value on first read.
Future<String?> read(String key) => _queued(() async {
  final db = await _openDb();
  if (db == null) return _readSessionStorage(key);
  try {
    final raw = await _idbGet(db, _entriesStore, key);
    if (raw == null) {
      final legacy = _readSessionStorage(key);
      if (legacy != null) {
        await _writeToDb(db, key, legacy);
        _deleteSessionStorage(key);
        return legacy;
      }
      return null;
    }
    if (!raw.isA<JSObject>()) {
      await _deleteFromDb(db, key);
      return null;
    }
    final obj = raw as JSObject;
    if (obj.has('iv') && obj.has('ct')) {
      final iv = _asBytes(obj['iv']);
      final ct = _asBytes(obj['ct']);
      final wrapKeyRaw = await _idbGet(db, _keysStore, _wrapKeyId);
      if (iv == null || ct == null || wrapKeyRaw == null || !_hasSubtle) {
        await _deleteFromDb(db, key);
        return null;
      }
      final decrypted = await web.window.crypto.subtle
          .decrypt(
            {'name': 'AES-GCM', 'iv': iv.toJS}.jsify()!,
            wrapKeyRaw as web.CryptoKey,
            ct.toJS,
          )
          .toDart;
      final plainBytes = (decrypted! as JSArrayBuffer).toDart.asUint8List();
      try {
        return utf8.decode(plainBytes);
      } finally {
        plainBytes.fillRange(0, plainBytes.length, 0);
      }
    }
    if (obj.has('plain')) {
      final plain = obj['plain'];
      if (plain != null && plain.isA<JSString>()) {
        return (plain as JSString).toDart;
      }
    }
    await _deleteFromDb(db, key);
    return null;
  } catch (e) {
    debugPrint('[session_key_cache_web.dart] Cannot read: $e');
    try {
      await _deleteFromDb(db, key);
    } catch (_) {
      // Best-effort cleanup of unreadable entry.
    }
    return null;
  }
});

/// Encrypts and writes [value] under [key] in IndexedDB (#6119).
Future<void> write(String key, String value) => _queued(() async {
  final db = await _openDb();
  if (db == null) {
    _writeSessionStorage(key, value);
    return;
  }
  try {
    await _writeToDb(db, key, value);
    _deleteSessionStorage(key);
  } catch (e) {
    debugPrint('[session_key_cache_web.dart] Cannot write: $e');
    _writeSessionStorage(key, value);
  }
});

/// Deletes [key] from IndexedDB (and destroys the wrapping key once the last
/// session key is removed) and clears any `sessionStorage` entry (#6119).
Future<void> delete(String key) => _queued(() async {
  _deleteSessionStorage(key);
  final db = await _openDb();
  if (db == null) return;
  try {
    await _deleteFromDb(db, key);
  } catch (e) {
    debugPrint('[session_key_cache_web.dart] Cannot delete: $e');
  }
});
