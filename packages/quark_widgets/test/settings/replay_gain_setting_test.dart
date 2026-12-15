import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

ValueKey<String> _option(ReplayGainMode mode) =>
    ValueKey('settings_replay_gain_${mode.name}');

/// The Settings section choosing music volume leveling (#4765).
void main() {
  testBothViewports('shows every mode and the attenuation-only note', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: ReplayGainSetting(mode: ReplayGainMode.album, onChanged: (_) {}),
      ),
      size: size,
    );

    for (final title in ['Off', 'Each song', 'Each album', 'Automatic']) {
      expect(find.text(title), findsOneWidget);
    }
    expect(find.textContaining('never quiet songs up'), findsOneWidget);
    expect(
      tester
          .widget<RadioGroup<ReplayGainMode>>(
            find.byType(RadioGroup<ReplayGainMode>),
          )
          .groupValue,
      ReplayGainMode.album,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('reports the mode picked', (tester) async {
    final picked = <ReplayGainMode>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: ReplayGainSetting(
          mode: ReplayGainMode.off,
          onChanged: picked.add,
        ),
      ),
    );

    await tester.tap(find.byKey(_option(ReplayGainMode.auto)));
    await tester.tap(find.byKey(_option(ReplayGainMode.track)));
    await tester.pump();

    expect(picked, [ReplayGainMode.auto, ReplayGainMode.track]);
  });

  testWidgets('a null callback disables the choices', (tester) async {
    await pumpAt(
      tester,
      const SingleChildScrollView(
        child: ReplayGainSetting(mode: ReplayGainMode.off),
      ),
    );

    for (final mode in ReplayGainMode.values) {
      expect(
        tester
            .widget<RadioListTile<ReplayGainMode>>(find.byKey(_option(mode)))
            .enabled,
        isFalse,
      );
    }
  });

  test('parse reads a stored name and nothing else', () {
    expect(ReplayGainMode.parse('auto'), ReplayGainMode.auto);
    expect(ReplayGainMode.parse('loud'), isNull);
    expect(ReplayGainMode.parse(3), isNull);
  });
}
