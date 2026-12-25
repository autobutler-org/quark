import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/models/document_draft.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/document_draft_store.dart';
import 'package:quark/utils/document_draft_store_memory.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/auth_salt.dart';
import '../support/secure_storage.dart';

const _one = 'http://one.local';
const _two = 'http://two.local';
const _pin = 'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=';

/// #5390: every way an account or a Quark leaves this device takes its unsaved
/// document drafts along, and an expired session does not.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final settings = AppSettings.instance;
  final stored = <String, String>{};
  final original = documentDraftStore;

  setUpAll(() => mockSecureStorage(stored));

  Future<bool> write(String host, String account) => documentDraftStore.write(
    host,
    account,
    DocumentDraft(
      path: 'a.qdoc',
      bytes: Uint8List.fromList([1]),
      writtenAt: DateTime.now(),
    ),
  );

  Future<bool> has(String host, String account) async =>
      await documentDraftStore.read(host, account, path: 'a.qdoc') != null;

  setUp(() async {
    stored.clear();
    documentDraftStore = MemoryDocumentDraftStore();
    SharedPreferences.setMockInitialValues({
      'hosts': jsonEncode([
        {'name': 'One', 'hostAddress': _one},
        {'name': 'Two', 'hostAddress': _two},
      ]),
      'activeHostIndex': 0,
    });
    await settings.load();
    await settings.setSessionToken('one-token');
    await settings.setUsername('ada');
    await write(_one, 'ada');
    await write(_two, 'ada');
  });

  tearDown(() {
    documentDraftStore = original;
    authHttpClientFactory = () => sharedHttpClient;
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
  });

  void answer(int status, [String body = '{}']) {
    final client = MockClient((_) async => http.Response(body, status));
    authHttpClientFactory = () => AuthSaltClient(client);
    resetSharedHttpClient();
    sharedHttpClientFactory = () => client;
  }

  Future<void> expire() async {
    answer(401);
    await expectLater(
      FilesService.createFolder('', 'New'),
      throwsA(isA<UnauthorizedException>()),
    );
    expect(settings.sessionToken, isNull);
  }

  test('signing out erases the account\'s drafts on that Quark', () async {
    answer(200);
    await AuthService.logout();

    expect(await has(_one, 'ada'), isFalse);
    expect(await write(_one, 'ada'), isFalse, reason: 'a late save timer');
    expect(await has(_two, 'ada'), isTrue);
  });

  test('signing back in after a sign-out keeps drafts again', () async {
    answer(200);
    await AuthService.logout();
    await AuthService.acceptSession(
      const LoginResult(sessionToken: 'next', username: 'ada'),
    );
    expect(await write(_one, 'ada'), isTrue);
  });

  test('deleting the account erases its drafts', () async {
    answer(200);
    await AuthService.deleteAccount(password: 'pw');
    expect(await has(_one, 'ada'), isFalse);
    expect(await has(_two, 'ada'), isTrue);
  });

  test('an expired session keeps drafts, and takes new ones', () async {
    await expire();
    expect(await has(_one, 'ada'), isTrue);
    expect(await write(_one, 'ada'), isTrue);

    await AuthService.acceptSession(
      const LoginResult(sessionToken: 'next', username: 'ada'),
    );
    expect(await has(_one, 'ada'), isTrue);
  });

  test('another account signing in after an expiry erases them', () async {
    await expire();
    await AuthService.acceptSession(
      const LoginResult(sessionToken: 'hers', username: 'grace'),
    );
    expect(await has(_one, 'ada'), isFalse);
    expect(await write(_one, 'ada'), isFalse);
    expect(await write(_one, 'grace'), isTrue);
    expect(await has(_two, 'ada'), isTrue);
  });

  test('an expiry met while deleting the account keeps them until another '
      'account signs in', () async {
    answer(401);
    await expectLater(
      AuthService.deleteAccount(password: 'pw'),
      throwsA(isA<UnauthorizedException>()),
    );
    expect(settings.username, isNull);
    expect(await has(_one, 'ada'), isTrue);

    await AuthService.acceptSession(
      const LoginResult(sessionToken: 'hers', username: 'grace'),
    );
    expect(await has(_one, 'ada'), isFalse);
  });

  test('switching to another Quark erases nothing', () async {
    await settings.setActiveIndex(1);
    expect(await has(_one, 'ada'), isTrue);
    expect(await has(_two, 'ada'), isTrue);
  });

  test('forgetting a Quark erases its drafts', () async {
    await settings.removeHost(0);
    expect(await has(_one, 'ada'), isFalse);
    expect(await has(_two, 'ada'), isTrue);
  });

  test('forgetting a Quark whose session expired erases them too', () async {
    await expire();
    await settings.removeHost(0);
    expect(await has(_one, 'ada'), isFalse);
  });

  test('a renamed Quark takes its drafts along', () async {
    await settings.moveHost(_one, 'http://kitchen.local');
    expect(await has(_one, 'ada'), isFalse);
    expect(await has('http://kitchen.local', 'ada'), isTrue);
  });

  test('an edited address keeps the drafts of the same Quark', () async {
    await settings.updateHost(
      0,
      HostEntry(name: 'One', hostAddress: _one, identityPublicKey: _pin),
    );
    await settings.changeHostAddress(
      0,
      hostAddress: 'http://10.0.0.9',
      identityPublicKey: _pin,
    );
    expect(await has(_one, 'ada'), isFalse);
    expect(await has('http://10.0.0.9', 'ada'), isTrue);
  });

  test('an edited address erases the drafts of a Quark that may be '
      'another', () async {
    await settings.changeHostAddress(0, hostAddress: 'http://10.0.0.9');
    await settings.updateHost(
      1,
      HostEntry(name: 'Two', hostAddress: 'http://10.0.0.8'),
    );
    for (final host in [_one, _two, 'http://10.0.0.9', 'http://10.0.0.8']) {
      expect(await has(host, 'ada'), isFalse, reason: host);
    }
  });

  test('renaming a saved Quark in the list touches no drafts', () async {
    await settings.updateHost(1, HostEntry(name: 'Den', hostAddress: _two));
    expect(await has(_two, 'ada'), isTrue);
  });
}
