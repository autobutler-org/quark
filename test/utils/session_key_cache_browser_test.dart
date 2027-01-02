@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/session_key_cache.dart';
import 'package:web/web.dart' as web;

@JS('JSON.stringify')
external JSString _jsonStringify(JSAny? value);

Future<web.IDBDatabase> _openRawDb() {
  final completer = Completer<web.IDBDatabase>();
  final req = web.window.indexedDB.open('quark_session_keys', 1);
  req.onsuccess = ((web.Event _) {
    completer.complete(req.result as web.IDBDatabase);
  }).toJS;
  req.onerror = ((web.Event _) {
    completer.completeError(StateError('failed to open quark_session_keys'));
  }).toJS;
  return completer.future;
}

Future<JSAny?> _readRawStore(web.IDBDatabase db, String storeName, String key) {
  final completer = Completer<JSAny?>();
  final tx = db.transaction(storeName.toJS, 'readonly');
  final req = tx.objectStore(storeName).get(key.toJS);
  req.onsuccess = ((web.Event _) {
    completer.complete(req.result);
  }).toJS;
  req.onerror = ((web.Event _) {
    completer.completeError(StateError('failed to read $storeName/$key'));
  }).toJS;
  return completer.future;
}

void main() {
  setUp(() async {
    web.window.sessionStorage.clear();
    await forgetSessionKeysForHost('https://quark.local');
    await forgetSessionKeysForHost('https://other.local');
  });

  test('wraps chat and vault keys in IndexedDB under a non-extractable '
      'WebCrypto AES-GCM key and never stores plaintext', () async {
    const host = 'https://quark.local';
    const secretChat = 'super-secret-chat-identity-seeds';
    const secretVault = 'super-secret-vault-key-material';

    await writeSessionKeyCache(chatSessionCacheKey(host), secretChat);
    await writeSessionKeyCache(vaultSessionCacheKey(host), secretVault);

    expect(await readSessionKeyCache(chatSessionCacheKey(host)), secretChat);
    expect(await readSessionKeyCache(vaultSessionCacheKey(host)), secretVault);
    expect(
      web.window.sessionStorage.getItem(chatSessionCacheKey(host)),
      isNull,
    );

    final db = await _openRawDb();
    try {
      final rawKey = await _readRawStore(db, 'keys', 'wrap_v1');
      expect(rawKey, isNotNull);
      final cryptoKey = rawKey! as web.CryptoKey;
      expect(cryptoKey.extractable, isFalse);

      final rawEntry = await _readRawStore(
        db,
        'entries',
        vaultSessionCacheKey(host),
      );
      expect(rawEntry, isNotNull);
      final entryObj = rawEntry! as JSObject;
      expect(entryObj.has('iv'), isTrue);
      expect(entryObj.has('ct'), isTrue);
      expect(entryObj.has('plain'), isFalse);
      final jsonText = _jsonStringify(entryObj);
      expect(jsonText.toDart, isNot(contains(secretVault)));
    } finally {
      db.close();
    }

    // Forgetting the host wipes both entries and destroys the wrapping key when
    // no entries remain.
    await forgetSessionKeysForHost(host);
    expect(await readSessionKeyCache(chatSessionCacheKey(host)), isNull);
    expect(await readSessionKeyCache(vaultSessionCacheKey(host)), isNull);

    final dbAfter = await _openRawDb();
    try {
      expect(await _readRawStore(dbAfter, 'keys', 'wrap_v1'), isNull);
      expect(
        await _readRawStore(dbAfter, 'entries', vaultSessionCacheKey(host)),
        isNull,
      );
    } finally {
      dbAfter.close();
    }
  });

  test('migrates pre-existing sessionStorage chat identity into IndexedDB and '
      'clears sessionStorage', () async {
    const host = 'https://quark.local';
    final key = chatSessionCacheKey(host);
    web.window.sessionStorage.setItem(key, 'tab-cached-seeds');

    expect(await readSessionKeyCache(key), 'tab-cached-seeds');
    expect(web.window.sessionStorage.getItem(key), isNull);
    // Still readable after sessionStorage was cleared.
    expect(await readSessionKeyCache(key), 'tab-cached-seeds');
  });
}
