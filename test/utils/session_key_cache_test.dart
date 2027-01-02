import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/session_key_cache.dart';

import '../support/secure_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final stored = <String, String>{};

  setUp(() {
    stored.clear();
    mockSecureStorage(stored);
  });

  test('normalizes host addresses consistently across trailing slashes and '
      'letter case while preserving web root "/"', () {
    expect(
      normalizeSessionKeyHost('https://Quark.Local/'),
      'https://quark.local',
    );
    expect(
      normalizeSessionKeyHost('  https://quark.local///  '),
      'https://quark.local',
    );
    expect(normalizeSessionKeyHost('/'), '/');
    expect(
      chatSessionCacheKey('https://Quark.local/'),
      'chat_identity:https://quark.local',
    );
    expect(
      vaultSessionCacheKey('https://Quark.local/'),
      'vault_key:https://quark.local',
    );
  });

  test('writes, reads, and forgets both chat and vault session keys on '
      'native secure storage', () async {
    const host = 'https://Quark.local/';
    await writeSessionKeyCache(chatSessionCacheKey(host), 'chat-seeds-b64');
    await writeSessionKeyCache(vaultSessionCacheKey(host), 'vault-key-json');

    expect(
      await readSessionKeyCache(chatSessionCacheKey('https://quark.local')),
      'chat-seeds-b64',
    );
    expect(
      await readSessionKeyCache(vaultSessionCacheKey('https://quark.local')),
      'vault-key-json',
    );

    await forgetSessionKeysForHost('https://quark.local');

    expect(await readSessionKeyCache(chatSessionCacheKey(host)), isNull);
    expect(await readSessionKeyCache(vaultSessionCacheKey(host)), isNull);
    expect(stored, isEmpty);
  });

  test('migrates and cleans up legacy un-normalized chat_identity host '
      'entries', () async {
    stored['chat_identity:https://Quark.local/'] = 'legacy-seeds';

    final read = await readChatSessionKey('https://Quark.local/');
    expect(read, 'legacy-seeds');

    await forgetSessionKeysForHost('https://Quark.local/');
    expect(stored, isEmpty);
  });

  test('handles missing Linux desktop keyring (PlatformException) gracefully '
      'without throwing', () async {
    mockSecureStorage(
      null,
      PlatformException(
        code: 'Libsecret error',
        message: 'The name org.freedesktop.secrets was not provided',
      ),
    );

    expect(
      await readSessionKeyCache(vaultSessionCacheKey('https://quark.local')),
      isNull,
    );
    await writeSessionKeyCache(
      vaultSessionCacheKey('https://quark.local'),
      'secret',
    );
    await deleteSessionKeyCache(vaultSessionCacheKey('https://quark.local'));
    await forgetSessionKeysForHost('https://quark.local');
  });
}
