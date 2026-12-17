import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show EqualizerPreset, EqualizerSettings;
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_quark_http.dart';
import '../support/secure_storage.dart';

/// #4766: the music equalizer belongs to the account on this device and
/// never crosses to another account or to the Quark.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final settings = AppSettings.instance;
  final bassy = EqualizerSettings(
    enabled: true,
    preampDb: -2,
    gainsDb: EqualizerPreset.moreBass.gainsDb,
  );

  Future<void> load({bool signedIn = true}) async {
    SharedPreferences.setMockInitialValues({
      'hosts': jsonEncode([
        {'name': 'One', 'hostAddress': 'http://one.local'},
      ]),
    });
    await settings.load();
    await settings.setSessionToken(signedIn ? 'token' : null);
    await settings.setUsername('alice');
  }

  setUpAll(mockSecureStorage);
  useFakeQuark();

  test('is off for an account that never set it', () async {
    await load();
    expect(settings.musicEqualizer.value, EqualizerSettings.off);
  });

  test('follows the account, and another account starts off', () async {
    await load();
    await settings.setMusicEqualizer(bassy);

    await settings.setUsername('bob');
    expect(settings.musicEqualizer.value, EqualizerSettings.off);

    await settings.setUsername('alice');
    expect(settings.musicEqualizer.value, bassy);
  });

  test('survives a restart', () async {
    await load();
    await settings.setMusicEqualizer(bassy);
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getString('personalSettings')!;

    SharedPreferences.setMockInitialValues({
      'hosts': jsonEncode([
        {'name': 'One', 'hostAddress': 'http://one.local'},
      ]),
      'usernames': jsonEncode({'http://one.local': 'alice'}),
      'personalSettings': stored,
    });
    await settings.load();
    expect(settings.musicEqualizer.value, bassy);
  });

  test('is never uploaded with the personal settings', () async {
    await load();
    await settings.setMusicEqualizer(bassy);
    final puts = <Map<String, dynamic>>[];
    answerWith((request) {
      if (request.method == 'PUT') {
        puts.add(jsonDecode(request.body) as Map<String, dynamic>);
      }
      return http.Response('{}', 200);
    });

    await SettingsService.refreshPersonalSettings();

    expect(puts, isNotEmpty);
    for (final body in puts) {
      expect(body.keys, isNot(contains('musicEqualizer')));
    }
  });
}
