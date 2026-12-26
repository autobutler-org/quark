import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/models/photo_map.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark_widgets/quark_widgets.dart' show PhotoMapTileSource;
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_quark_http.dart';
import '../support/secure_storage.dart';

/// #4277: the photo map follows the account across devices, with the
/// Quark's defaults applied by the Quark, and gates the map through
/// [AppSettings].
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final settings = AppSettings.instance;

  Future<void> load({bool signedIn = true}) async {
    SharedPreferences.setMockInitialValues({
      'hosts': jsonEncode([
        {'name': 'One', 'hostAddress': 'http://one.local'},
      ]),
    });
    await settings.load();
    await settings.setSessionToken(signedIn ? 'token' : null);
    await settings.setUsername('ana');
  }

  setUpAll(mockSecureStorage);
  useFakeQuark();
  setUp(load);

  test('reads the photo map the account gets', () async {
    answer(200, {
      'enabled': false,
      'tiles': 'openStreetMap',
      'customTileUrl': '',
      'defaults': {'enabled': true, 'openStreetMapAllowed': false},
    });

    final map = await SettingsService.getMyPhotoMap();

    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '$apiBasePath/settings/photo-map');
    expect(requests.single.headers['Authorization'], 'Bearer token');
    expect(map.enabled, isFalse);
    expect(map.tiles, PhotoMapTileSource.openStreetMap);
    expect(map.defaults.openStreetMapAllowed, isFalse);
  });

  test('saves a choice and keeps every other setting', () async {
    answerWith(
      (request) => http.Response(
        request.method == 'GET'
            ? jsonEncode({'themeColor': 'violet', 'photoMapEnabled': true})
            : request.body,
        200,
      ),
    );

    final saved = await SettingsService.setMyPhotoMap(
      tiles: PhotoMapTileSource.custom,
      customTileUrl: 'https://tiles.example/{z}/{x}/{y}.png',
    );

    expect(requests.map((r) => r.method), ['GET', 'PUT']);
    expect(jsonDecode(requests.last.body), {
      'themeColor': 'violet',
      'photoMapEnabled': true,
      'photoMapTiles': 'custom',
      'photoMapCustomTileUrl': 'https://tiles.example/{z}/{x}/{y}.png',
    });
    expect(saved.tiles, PhotoMapTileSource.custom);
    expect(saved.enabled, isTrue);
  });

  test('an admin saves the defaults', () async {
    answerWith((request) => http.Response(request.body, 200));

    final saved = await SettingsService.setPhotoMapDefaults(
      const PhotoMapDefaults(enabled: false, openStreetMapAllowed: true),
    );

    expect(requests.single.method, 'PUT');
    expect(requests.single.url.path, '$apiBasePath/settings/photo-map');
    expect(jsonDecode(requests.single.body), {
      'enabled': false,
      'openStreetMapAllowed': true,
    });
    expect(saved.enabled, isFalse);
  });

  group('refreshPhotoMap', () {
    test('turns the map off on this device when the account has', () async {
      expect(settings.photoMapEnabled.value, isTrue);
      answer(200, {
        'enabled': false,
        'tiles': 'quark',
        'customTileUrl': '',
        'defaults': {'enabled': true, 'openStreetMapAllowed': true},
      });

      await SettingsService.refreshPhotoMap();

      expect(settings.photoMapEnabled.value, isFalse);
    });

    test('keeps it per account on this Quark', () async {
      await SettingsService.refreshPhotoMap(
        fetch: () async => const PhotoMap(
          enabled: false,
          tiles: PhotoMapTileSource.custom,
          customTileUrl: 'https://tiles.example/{z}/{x}/{y}.png',
        ),
      );

      // Another account on the same Quark wears its own.
      await settings.setUsername('ben');
      expect(settings.photoMapEnabled.value, isTrue);
      expect(settings.photoMapTiles.value, PhotoMapTileSource.quark);

      await settings.setUsername('ana');
      expect(settings.photoMapEnabled.value, isFalse);
      expect(settings.photoMapTiles.value, PhotoMapTileSource.custom);
      expect(
        settings.photoMapCustomTileUrl.value,
        'https://tiles.example/{z}/{x}/{y}.png',
      );
    });

    test('drops an answer for an account that signed out meanwhile', () async {
      await SettingsService.refreshPhotoMap(
        fetch: () async {
          await settings.setSessionToken(null);
          return const PhotoMap(
            enabled: false,
            tiles: PhotoMapTileSource.quark,
          );
        },
      );

      expect(settings.photoMapEnabled.value, isTrue);
    });

    test('keeps what it knew when the Quark cannot answer', () async {
      answer(500, {'error': 'boom'});

      expect(await SettingsService.refreshPhotoMap(), isNull);
      expect(settings.photoMapEnabled.value, isTrue);
    });

    test('asks nothing signed out', () async {
      await settings.setSessionToken(null);

      expect(await SettingsService.refreshPhotoMap(), isNull);
      expect(requests, isEmpty);
    });
  });
}
