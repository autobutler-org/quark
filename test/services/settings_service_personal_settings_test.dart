import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/models/photo_download_format.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_quark_http.dart';
import '../support/secure_storage.dart';

/// #1914: the personal preferences that follow the account across devices.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final settings = AppSettings.instance;

  /// Boots [AppSettings] on one host with this device's preferences set
  /// away from their defaults, signed in when [signedIn]. [stored] adds to
  /// or overrides the device's preferences.
  Future<void> load({
    bool signedIn = true,
    Map<String, Object> stored = const {},
  }) async {
    SharedPreferences.setMockInitialValues({
      'hosts': jsonEncode([
        {'name': 'One', 'hostAddress': 'http://one.local'},
        {'name': 'Two', 'hostAddress': 'http://two.local'},
      ]),
      'themeMode': 'dark',
      'refreshIntervalSeconds': 30,
      'document_editor_auto_save': false,
      'document_editor_dark_page': true,
      'photoDownloadFormat': 'compatible',
      ...stored,
    });
    await settings.load();
    await settings.setSessionToken(signedIn ? 'token' : null);
  }

  /// Serves `/settings/me` from [stored] the way the Quark does: a GET reads
  /// it, a PUT replaces it whole.
  void serve(Map<String, dynamic> stored) => answerWith((request) {
    if (request.method == 'PUT') {
      stored
        ..clear()
        ..addAll(jsonDecode(request.body) as Map<String, dynamic>);
    }
    return http.Response(jsonEncode(stored), 200);
  });

  setUpAll(mockSecureStorage);
  useFakeQuark();

  group('refreshPersonalSettings', () {
    test('uploads what the account lacks, once, from this device', () async {
      await load();
      final stored = <String, dynamic>{'themeColor': 'violet'};
      serve(stored);

      await SettingsService.refreshPersonalSettings();

      expect(requests.map((r) => r.method), ['GET', 'GET', 'PUT']);
      expect(stored, {
        'themeColor': 'violet',
        'themeMode': 'dark',
        'refreshIntervalSeconds': 30,
        'documentAutoSave': false,
        'documentDarkPage': true,
        'photoDownloadFormat': 'compatible',
        'removeDownloadLocation': true,
        'removeDownloadCamera': false,
      });
      expect(settings.themeMode.value, ThemeMode.dark);
    });

    test('uploads only the missing ones, and applies the rest', () async {
      await load();
      final stored = <String, dynamic>{'themeMode': 'light'};
      serve(stored);

      await SettingsService.refreshPersonalSettings();

      expect(requests.where((r) => r.method == 'PUT'), hasLength(1));
      expect(stored, {
        'themeMode': 'light',
        'refreshIntervalSeconds': 30,
        'documentAutoSave': false,
        'documentDarkPage': true,
        'photoDownloadFormat': 'compatible',
        'removeDownloadLocation': true,
        'removeDownloadCamera': false,
      });
      expect(settings.themeMode.value, ThemeMode.light);
    });

    test("the account's values replace this device's, with no save", () async {
      await load();
      serve({
        'themeMode': 'light',
        'refreshIntervalSeconds': 0,
        'documentAutoSave': true,
        'documentDarkPage': false,
        'photoDownloadFormat': 'original',
        'removeDownloadLocation': false,
        'removeDownloadCamera': true,
      });

      await SettingsService.refreshPersonalSettings();

      expect(requests.map((r) => r.method), ['GET']);
      expect(settings.removeDownloadLocation.value, false);
      expect(settings.removeDownloadCamera.value, true);
      expect(settings.themeMode.value, ThemeMode.light);
      expect(settings.refreshIntervalSeconds, 0);
      expect(settings.documentAutoSave.value, true);
      expect(settings.documentDarkPage.value, false);
      expect(settings.photoDownloadFormat.value, PhotoDownloadFormat.original);
      // Kept on the device for the next start's first frame.
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('themeMode'), 'light');
      expect(prefs.getBool('document_editor_dark_page'), false);
      expect(prefs.getString('photoDownloadFormat'), 'original');
    });

    test("applies the account's drawer order but never uploads one", () async {
      await load();
      await settings.setDrawerOrder(const ['photos']);
      final stored = <String, dynamic>{};
      serve(stored);

      await SettingsService.refreshPersonalSettings();
      expect(stored, isNot(contains('drawerOrder')));
      expect(settings.drawerOrder.value, ['photos']);

      stored['drawerOrder'] = ['music', 'files'];
      await SettingsService.refreshPersonalSettings();
      expect(settings.drawerOrder.value, ['music', 'files']);
    });

    test('setMyDrawerOrder saves the order and keeps the rest', () async {
      await load();
      final stored = <String, dynamic>{'themeColor': 'violet'};
      serve(stored);

      await SettingsService.setMyDrawerOrder(const ['music', 'files']);

      expect(stored, {
        'themeColor': 'violet',
        'drawerOrder': ['music', 'files'],
      });
      expect(settings.drawerOrder.value, ['music', 'files']);
    });

    test('drops an answer that arrives after the session changed', () async {
      await load();
      answerWith((request) async {
        await settings.setSessionToken('other');
        return http.Response(jsonEncode({'themeMode': 'light'}), 200);
      });

      await SettingsService.refreshPersonalSettings();

      expect(requests.map((r) => r.method), ['GET']);
      expect(settings.themeMode.value, ThemeMode.dark);
    });

    test('signed out, asks nothing', () async {
      await load(signedIn: false);
      serve({});

      await SettingsService.refreshPersonalSettings();

      expect(requests, isEmpty);
    });

    test('a failure does not throw', () async {
      await load();
      answer(500, {'error': 'boom'});

      await SettingsService.refreshPersonalSettings();

      expect(settings.themeMode.value, ThemeMode.dark);
    });
  });

  /// Each Quark and account's last values on this device, as stored.
  Future<Map<String, dynamic>> slots() async {
    final prefs = await SharedPreferences.getInstance();
    return jsonDecode(prefs.getString('personalSettings') ?? '{}')
        as Map<String, dynamic>;
  }

  /// One slot holding [theme] and [interval], with the editor prefs on.
  Map<String, Object> slot(String theme, int interval) => {
    'themeMode': theme,
    'refreshIntervalSeconds': interval,
    'document_editor_auto_save': true,
    'document_editor_dark_page': false,
    'photoDownloadFormat': 'original',
    'removeDownloadLocation': true,
    'removeDownloadCamera': false,
  };

  group('per Quark and account', () {
    test(
      'switching host or account restores that pair, with no fetch',
      () async {
        await load(
          stored: {
            'usernames': jsonEncode({
              'http://one.local': 'alice',
              'http://two.local': 'bob',
            }),
            'personalSettings': jsonEncode({
              'http://one.local': {
                'alice': slot('light', 60),
                'carol': slot('system', 0),
              },
              'http://two.local': {'bob': slot('light', 120)},
            }),
          },
        );
        serve({});

        expect(settings.themeMode.value, ThemeMode.light);
        expect(settings.refreshIntervalSeconds, 60);
        expect(settings.documentAutoSave.value, true);
        expect(settings.documentDarkPage.value, false);

        await settings.setActiveIndex(1);
        expect(settings.refreshIntervalSeconds, 120);

        await settings.setActiveIndex(0);
        await settings.setUsername('carol');
        expect(settings.themeMode.value, ThemeMode.system);
        expect(settings.refreshIntervalSeconds, 0);
        expect(requests, isEmpty);
      },
    );

    test("an account with no slot keeps this device's values", () async {
      await load(
        stored: {
          'usernames': jsonEncode({'http://one.local': 'alice'}),
        },
      );

      // Not the code defaults: the upgrade upload sends these.
      expect(settings.themeMode.value, ThemeMode.dark);
      expect(settings.refreshIntervalSeconds, 30);
      expect(settings.documentAutoSave.value, false);
      expect(settings.documentDarkPage.value, true);
      expect((await slots())['http://one.local']['alice'], {
        'themeMode': 'dark',
        'refreshIntervalSeconds': 30,
        'document_editor_auto_save': false,
        'document_editor_dark_page': true,
        'photoDownloadFormat': 'compatible',
        'removeDownloadLocation': true,
        'removeDownloadCamera': false,
      });
    });

    test('a change while signed out is kept for that account', () async {
      await load(
        signedIn: false,
        stored: {
          'usernames': jsonEncode({'http://one.local': 'alice'}),
        },
      );
      serve({});

      await SettingsService.setMyThemeMode(ThemeMode.light);
      await settings.setUsername('bob');
      await settings.setThemeMode(ThemeMode.system);
      await settings.setUsername('alice');

      expect(settings.themeMode.value, ThemeMode.light);
      expect(requests, isEmpty);
    });

    test("the account's values land in its slot", () async {
      await load(
        stored: {
          'usernames': jsonEncode({'http://one.local': 'alice'}),
        },
      );
      serve({
        'themeMode': 'light',
        'refreshIntervalSeconds': 0,
        'documentAutoSave': true,
        'documentDarkPage': false,
        'photoDownloadFormat': 'original',
      });

      await SettingsService.refreshPersonalSettings();

      expect((await slots())['http://one.local']['alice'], slot('light', 0));
    });
  });

  group('the setters', () {
    test('coalesces concurrent getMySettings reads into one request', () async {
      await load();
      final completer = Completer<http.Response>();
      answerWith((_) => completer.future);

      final futures = List.generate(6, (_) => SettingsService.getMySettings());
      completer.complete(
        http.Response(jsonEncode({'themeColor': 'violet'}), 200),
      );
      final results = await Future.wait(futures);

      expect(requests, hasLength(1));
      expect(results, everyElement({'themeColor': 'violet'}));
      // Callers receive isolated copies so mutating one cannot corrupt others.
      results.first['themeColor'] = 'mutated';
      expect(results.last['themeColor'], 'violet');
    });

    test(
      'serializes concurrent updateMySettings writes without clobbering',
      () async {
        await load();
        final stored = <String, dynamic>{'themeColor': 'violet'};
        final firstGet = Completer<void>();
        var getCount = 0;
        answerWith((request) async {
          if (request.method == 'GET') {
            getCount++;
            if (getCount == 1) await firstGet.future;
            return http.Response(jsonEncode(stored), 200);
          }
          stored
            ..clear()
            ..addAll(jsonDecode(request.body) as Map<String, dynamic>);
          return http.Response(jsonEncode(stored), 200);
        });

        final writeA = SettingsService.updateMySettings(
          (current) => {...current, 'removeDownloadLocation': false},
        );
        final writeB = SettingsService.updateMySettings(
          (current) => {...current, 'removeDownloadCamera': true},
        );
        firstGet.complete();
        await Future.wait([writeA, writeB]);

        expect(stored, {
          'themeColor': 'violet',
          'removeDownloadLocation': false,
          'removeDownloadCamera': true,
        });
      },
    );

    test('signed in, save locally and merge into the account', () async {
      await load();
      final stored = <String, dynamic>{'themeColor': 'violet'};
      serve(stored);

      await SettingsService.setMyDocumentDarkPage(false);

      expect(settings.documentDarkPage.value, false);
      expect(stored, {'themeColor': 'violet', 'documentDarkPage': false});
    });

    test('the photo download format follows the account (#4188)', () async {
      await load();
      final stored = <String, dynamic>{'themeColor': 'violet'};
      serve(stored);

      await SettingsService.setMyPhotoDownloadFormat(
        PhotoDownloadFormat.original,
      );

      expect(settings.photoDownloadFormat.value, PhotoDownloadFormat.original);
      expect(stored, {
        'themeColor': 'violet',
        'photoDownloadFormat': 'original',
      });
    });

    test('the download toggles follow the account (#4496)', () async {
      await load();
      final stored = <String, dynamic>{'themeColor': 'violet'};
      serve(stored);

      await SettingsService.setMyRemoveDownloadLocation(false);
      await SettingsService.setMyRemoveDownloadCamera(true);

      expect(settings.removeDownloadLocation.value, false);
      expect(settings.removeDownloadCamera.value, true);
      expect(settings.downloadStrip.query, {
        'stripLocation': 'false',
        'stripCamera': 'true',
      });
      expect(stored, {
        'themeColor': 'violet',
        'removeDownloadLocation': false,
        'removeDownloadCamera': true,
      });

      // PUT replaces the settings whole: another save keeps them.
      await SettingsService.setMyThemeMode(ThemeMode.light);
      expect(stored['removeDownloadLocation'], false);
      expect(stored['removeDownloadCamera'], true);
    });

    test('signed out, save only locally', () async {
      await load(signedIn: false);
      serve({});

      await SettingsService.setMyThemeMode(ThemeMode.light);

      expect(settings.themeMode.value, ThemeMode.light);
      expect(requests, isEmpty);
    });

    test('keep the local change when the account refuses it', () async {
      await load();
      answer(500, {'error': 'boom'});

      await expectLater(
        SettingsService.setMyRefreshIntervalSeconds(60),
        throwsException,
      );
      expect(settings.refreshIntervalSeconds, 60);
      await SettingsService.logFailure(
        SettingsService.setMyDocumentAutoSave(true),
      );
      expect(settings.documentAutoSave.value, true);
    });
  });
}
