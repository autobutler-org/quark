import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _switch = ValueKey('settings_lyrics_lookup');

/// The household's Settings switch for looking up lyrics online.
void main() {
  testBothViewports('says what is sent and to whom, and reports a flip', (
    tester,
    size,
  ) async {
    final changes = <bool>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: LyricsLookupSetting(
          enabled: false,
          service: 'LRCLIB',
          host: 'lrclib.net',
          onChanged: changes.add,
        ),
      ),
      size: size,
    );

    expect(find.text('Look up lyrics online'), findsOneWidget);
    expect(
      find.textContaining(
        'Quark will send the song title, artist, album, and length to '
        'LRCLIB (lrclib.net)',
      ),
      findsOneWidget,
    );
    expect(tester.widget<SettingsRow>(find.byKey(_switch)).value, isFalse);

    await tester.tap(find.byKey(_switch));
    await tester.pump();

    expect(changes, [true]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a null onChanged disables the switch', (tester) async {
    await pumpAt(
      tester,
      const LyricsLookupSetting(
        enabled: true,
        service: 'LRCLIB',
        host: 'lrclib.net',
      ),
    );

    expect(tester.widget<SettingsRow>(find.byKey(_switch)).onChanged, isNull);
  });
}
