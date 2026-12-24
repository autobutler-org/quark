import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/lyrics_lookup_setting_controller.dart';
import 'package:quark/models/lyrics_lookup.dart';
import 'package:quark/utils/error_text.dart';

LyricsLookupSettings _settings(bool enabled) => LyricsLookupSettings(
  enabled: enabled,
  service: 'LRCLIB',
  host: 'lrclib.net',
);

/// The household's Settings switch for looking up lyrics online.
void main() {
  test('reads the switch and saves a flip', () async {
    final saved = <bool>[];
    final c = LyricsLookupSettingController(
      getSettings: () async => _settings(false),
      saveEnabled: (on) async {
        saved.add(on);
        return _settings(on);
      },
    );
    addTearDown(c.dispose);

    expect(c.hasLoaded, isFalse);
    expect(c.enabled, isFalse);

    await c.load();
    expect(c.hasLoaded, isTrue);
    expect(c.enabled, isFalse);
    expect(c.service, 'LRCLIB');
    expect(c.host, 'lrclib.net');

    await c.setEnabled(true);
    expect(saved, [true]);
    expect(c.enabled, isTrue);
    expect(c.isSaving, isFalse);
    expect(c.error, isNull);
  });

  test('a failed save puts the switch back', () async {
    final c = LyricsLookupSettingController(
      getSettings: () async => _settings(false),
      saveEnabled: (_) async => throw const ApiException(403),
    );
    addTearDown(c.dispose);
    await c.load();

    await c.setEnabled(true);

    expect(c.enabled, isFalse);
    expect(c.service, 'LRCLIB');
    expect(c.error, isNotNull);
  });

  test('a failed load leaves it unloaded with a reason', () async {
    final c = LyricsLookupSettingController(
      getSettings: () async => throw const ApiException(500),
    );
    addTearDown(c.dispose);

    await c.load();

    expect(c.hasLoaded, isFalse);
    expect(c.enabled, isFalse);
    expect(
      c.error,
      Errors.message(const ApiException(500), 'load your settings'),
    );
  });
}
