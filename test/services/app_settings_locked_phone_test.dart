import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/device_pairing_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _host = 'https://quark.local';
const _old = 'unlocked';
const _new = 'first_unlock_this_device';
const _pairing = StoredPairing(
  authKey: 'key',
  controlUrl: 'https://control',
  quarkAddress: '100.64.0.1',
);

/// An iPhone's keychain as flutter_secure_storage_darwin 0.4.3 uses it: a read
/// looks at every level, a write at another level deletes the item and adds it
/// again, and a locked phone refuses items stored as readable while unlocked.
class _Keychain {
  final Map<String, ({String value, String level})> items = {};
  bool locked = false;
  bool refusesNewLevel = false;
  int writes = 0;

  Future<Object?> answer(MethodCall call) async {
    final key = call.arguments['key'] as String;
    final item = items[key];
    switch (call.method) {
      case 'read':
        if (locked && item?.level == _old) {
          throw PlatformException(code: '-25308');
        }
        return item?.value;
      case 'write':
        writes++;
        final level = call.arguments['options']['accessibility'] as String;
        if (item?.level != level) items.remove(key);
        if (refusesNewLevel && level == _new) {
          throw PlatformException(code: '-34018');
        }
        items[key] = (value: call.arguments['value'] as String, level: level);
      case 'delete':
        items.remove(key);
    }
    return null;
  }
}

/// #5602: the long photo backup runs overnight with the iPhone locked, so it
/// has to be able to read the saved sign-in and pairing.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final settings = AppSettings.instance;
  late _Keychain keychain;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    keychain = _Keychain();
    messenger.setMockMethodCallHandler(channel, keychain.answer);
    SharedPreferences.setMockInitialValues({
      'hosts': '[{"name":"Home","hostAddress":"$_host"}]',
      'activeHostIndex': 0,
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  /// What an earlier version left: a sign-in and a pairing, readable only
  /// while the phone is unlocked.
  Future<void> signedInBefore() async {
    await settings.load();
    await settings.setSessionToken('token');
    await DevicePairingStore.savePairing(_host, _pairing);
    keychain.items.updateAll((_, item) => (value: item.value, level: _old));
    keychain.writes = 0;
  }

  test('a new sign-in and pairing can be read while locked', () async {
    await settings.load();
    await settings.setSessionToken('token');
    await DevicePairingStore.savePairing(_host, _pairing);

    keychain.locked = true;
    await settings.load();

    expect(settings.sessionToken, 'token');
    expect(settings.sessionUnreadable, isFalse);
    expect(await DevicePairingStore.readPairing(_host), isNotNull);
  });

  test('an update signs nobody out and moves what was saved', () async {
    await signedInBefore();
    await settings.load();
    expect(settings.sessionToken, 'token');

    await settings.keepSignInReadableWhileLocked();

    expect(keychain.items, hasLength(2));
    expect(keychain.items.values.map((i) => i.level).toSet(), {_new});
    keychain.locked = true;
    await settings.load();
    expect(settings.sessionToken, 'token');
    expect(await DevicePairingStore.readPairing(_host), isNotNull);

    keychain.writes = 0;
    await settings.keepSignInReadableWhileLocked();
    expect(keychain.writes, 0, reason: 'it moves only once');
  });

  test('a failed move keeps the old items and tries again', () async {
    await signedInBefore();
    await settings.load();
    final before = Map.of(keychain.items);
    keychain.refusesNewLevel = true;

    await settings.keepSignInReadableWhileLocked();

    expect(keychain.items, before);
    await settings.load();
    expect(settings.sessionToken, 'token');

    keychain.refusesNewLevel = false;
    await settings.keepSignInReadableWhileLocked();
    expect(keychain.items.values.map((i) => i.level).toSet(), {_new});
  });

  test('an unreadable sign-in is not a signed-out one', () async {
    await signedInBefore();
    final before = Map.of(keychain.items);
    keychain.locked = true;

    await settings.load();
    await settings.keepSignInReadableWhileLocked();

    expect(settings.sessionToken, isNull);
    expect(settings.sessionUnreadable, isTrue);
    expect(keychain.items, before);

    keychain.locked = false;
    await settings.load();
    expect(settings.sessionToken, 'token');
    expect(settings.sessionUnreadable, isFalse);
  });

  test('signed out reads as signed out', () async {
    await settings.load();
    expect(settings.sessionToken, isNull);
    expect(settings.sessionUnreadable, isFalse);
  });
}
