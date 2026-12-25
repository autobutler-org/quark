import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/secure_storage.dart';

/// A Quark that answers every request with one canned response, and remembers
/// what it was asked.
class _RecordingClient extends http.BaseClient {
  _RecordingClient({this.statusCode = 200, required this.body});

  final int statusCode;
  final String body;
  final requests = <http.BaseRequest>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    return http.StreamedResponse(
      Stream.value(utf8.encode(body)),
      statusCode,
      request: request,
    );
  }
}

/// #1898: the app learns whether the signed-in user is an admin from
/// GET /auth/status, and keeps it where the router and drawer can read it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final stored = <String, String>{};

  setUpAll(() {
    mockSecureStorage(stored);
  });

  final settings = AppSettings.instance;

  setUp(() async {
    stored.clear();
    SharedPreferences.setMockInitialValues({
      'hosts': jsonEncode([
        {'name': 'One', 'hostAddress': 'http://one.local'},
      ]),
      'activeHostIndex': 0,
    });
    await settings.load();
    settings.isAdmin.value = false;
    settings.clearApps();
    settings.clearLandingApp();
    settings.clearPinnedApps();
  });

  tearDown(() {
    settings.clearApps();
    settings.clearLandingApp();
    settings.clearPinnedApps();
    authHttpClientFactory = () => sharedHttpClient;
  });

  _RecordingClient serve(String body, {int statusCode = 200}) {
    final client = _RecordingClient(statusCode: statusCode, body: body);
    authHttpClientFactory = () => client;
    return client;
  }

  test('an admin session is reported as admin', () async {
    await settings.setSessionToken('admin-token');
    final client = serve('{"setup":true,"username":"ada","isAdmin":true}');

    await AuthService.refreshAccount();

    expect(
      client.requests.single.headers['Authorization'],
      'Bearer admin-token',
    );
    expect(settings.isAdmin.value, isTrue);
    expect(settings.username, 'ada');
  });

  test('a demoted admin loses the flag on the next refresh', () async {
    await settings.setSessionToken('admin-token');
    serve('{"setup":true,"username":"ada","isAdmin":true}');
    await AuthService.refreshAccount();
    expect(settings.isAdmin.value, isTrue);

    serve('{"setup":true,"username":"ada","isAdmin":false}');
    await AuthService.refreshAccount();

    expect(settings.isAdmin.value, isFalse);
  });

  test('without a session there is no admin and no request', () async {
    settings.isAdmin.value = true;
    final client = serve('{"setup":true}');

    await AuthService.refreshAccount();

    expect(settings.isAdmin.value, isFalse);
    expect(client.requests, isEmpty);
  });

  test('a refresh records the account id and picture version', () async {
    await settings.setSessionToken('token');
    serve(
      '{"setup":true,"username":"ada","isAdmin":false,"userId":4,'
      '"avatarUpdatedAt":1790000000000}',
    );
    await AuthService.refreshAccount();
    expect(settings.userId.value, 4);
    expect(settings.avatarUpdatedAt.value, 1790000000000);

    // The picture was removed elsewhere: the status leaves the field out.
    serve('{"setup":true,"username":"ada","isAdmin":false,"userId":4}');
    await AuthService.refreshAccount();
    expect(settings.avatarUpdatedAt.value, isNull);

    await settings.setSessionToken(null);
    await AuthService.refreshAccount();
    expect(settings.userId.value, isNull);
  });

  test('an anonymous status call sends no credentials', () async {
    final client = serve('{"setup":true}');

    final status = await AuthService.checkStatus();

    expect(
      client.requests.single.headers.containsKey('Authorization'),
      isFalse,
    );
    expect(status.setupComplete, isTrue);
    expect(status.username, isNull);
    expect(status.isAdmin, isFalse);
    expect(status.apps, isNull);
  });

  test(
    'parses apps from /auth/status and defaults omitted apps to all',
    () async {
      await settings.setSessionToken('token');
      serve(
        '{"setup":true,"username":"ada","apps":["chat","vault"],'
        '"grantableApps":["files","chat","vault","feeds"]}',
      );
      await AuthService.refreshAccount();
      expect(settings.grantableApps, {'files', 'chat', 'vault', 'feeds'});
      expect(settings.apps.value, {'chat', 'vault'});
      expect(settings.effectiveApps, {'chat', 'vault'});

      // Empty grant list stays empty rather than expanding to every app.
      serve('{"setup":true,"username":"ada","apps":[]}');
      await AuthService.refreshAccount();
      expect(settings.apps.value, isEmpty);
      expect(settings.effectiveApps, isEmpty);

      // An older Quark that omits apps grants every app.
      serve('{"setup":true,"username":"ada"}');
      await AuthService.refreshAccount();
      expect(settings.effectiveApps, AppId.all.toSet());

      // Clearing the session resets loaded apps.
      await settings.setSessionToken(null);
      await AuthService.refreshAccount();
      expect(settings.apps.value, isNull);
    },
  );

  // Music, Videos and Feeds used to follow other apps' grants (#5325).
  test('a Quark from before the three were grantable still shows them, '
      'and offers no choice it would refuse', () async {
    await settings.setSessionToken('token');
    for (final (granted, shown) in [
      ('"files"', {'files', 'music', 'videos', 'feeds'}),
      ('"photos"', {'photos', 'videos', 'feeds'}),
      ('"chat"', {'chat', 'feeds'}),
      ('', <String>{}),
    ]) {
      serve('{"setup":true,"username":"ada","apps":[$granted]}');
      await AuthService.refreshAccount();
      expect(settings.apps.value, shown);
      expect(settings.grantableApps, hasLength(9));
      expect(
        settings.selectableApps.intersection({'music', 'videos', 'feeds'}),
        isEmpty,
      );
    }

    await settings.setSessionToken(null);
    await AuthService.refreshAccount();
    expect(settings.grantableApps, AppId.all.toSet());
  });

  test(
    'parses landingApp from /auth/status, persists per account, and clears in memory on sign-out (#4120)',
    () async {
      await settings.setSessionToken('token');
      serve(
        '{"setup":true,"username":"ada","apps":["files","chat"],'
        '"landingApp":"chat"}',
      );

      final status = await AuthService.checkStatus();
      expect(status.landingAppProvided, isTrue);
      expect(status.landingApp, 'chat');

      await AuthService.refreshAccount();
      expect(settings.landingApp.value, 'chat');

      // Clearing back to null updates landingApp.
      serve(
        '{"setup":true,"username":"ada","apps":["files","chat"],"landingApp":null}',
      );
      await AuthService.refreshAccount();
      expect(settings.landingApp.value, isNull);

      // Omitted landingApp (anonymous or older Quark) sets landingAppProvided false.
      serve('{"setup":true}');
      final anon = await AuthService.checkStatus();
      expect(anon.landingAppProvided, isFalse);
      expect(anon.landingApp, isNull);

      // Restore cached value for signed-in session across reload, and clear in
      // memory without wiping storage on sign-out.
      serve(
        '{"setup":true,"username":"ada","apps":["files","photos"],'
        '"landingApp":"photos"}',
      );
      await AuthService.refreshAccount();
      expect(settings.landingApp.value, 'photos');

      await settings.load();
      expect(settings.landingApp.value, 'photos');

      await settings.setSessionToken(null);
      await AuthService.refreshAccount();
      expect(settings.landingApp.value, isNull);
    },
  );

  test(
    'parses pinnedApps from /auth/status, persists per account, and clears in memory on sign-out (#4662)',
    () async {
      await settings.setSessionToken('token');
      serve(
        '{"setup":true,"username":"ada","apps":["files","photos","calendar","chat"],'
        '"pinnedApps":["photos","calendar","chat"]}',
      );

      final status = await AuthService.checkStatus();
      expect(status.pinnedAppsProvided, isTrue);
      expect(status.pinnedApps, ['photos', 'calendar', 'chat']);

      await AuthService.refreshAccount();
      expect(settings.pinnedApps.value, ['photos', 'calendar', 'chat']);

      // Cached value restores across settings reload for the signed-in session.
      await settings.load();
      expect(settings.pinnedApps.value, ['photos', 'calendar', 'chat']);

      // Updating to empty clears pinnedApps.
      serve(
        '{"setup":true,"username":"ada","apps":["files","photos","calendar","chat"],'
        '"pinnedApps":[]}',
      );
      await AuthService.refreshAccount();
      expect(settings.pinnedApps.value, isEmpty);

      // Omitted pinnedApps sets pinnedAppsProvided false.
      serve('{"setup":true}');
      final omitted = await AuthService.checkStatus();
      expect(omitted.pinnedAppsProvided, isFalse);
      expect(omitted.pinnedApps, isEmpty);

      // Sign-out clears in memory without losing per-account storage.
      serve(
        '{"setup":true,"username":"ada","apps":["files","photos"],'
        '"pinnedApps":["photos"]}',
      );
      await AuthService.refreshAccount();
      expect(settings.pinnedApps.value, ['photos']);
      await settings.setSessionToken(null);
      await AuthService.refreshAccount();
      expect(settings.pinnedApps.value, isEmpty);
    },
  );
}
