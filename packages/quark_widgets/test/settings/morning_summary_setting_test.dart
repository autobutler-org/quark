import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _switch = ValueKey('settings_morning_summary');
const _time = ValueKey('settings_morning_summary_time');
const _note = ValueKey('settings_morning_summary_note');

/// The Settings section for the morning summary.
void main() {
  testBothViewports('on: the switch, the time and the note', (
    tester,
    size,
  ) async {
    final changes = <bool>[];
    var picks = 0;
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: MorningSummarySetting(
          enabled: true,
          timeLabel: '7:30 AM',
          onChanged: changes.add,
          onPickTime: () => picks++,
          note: 'Alerts are off for Quark on this phone.',
        ),
      ),
      size: size,
    );

    expect(find.text("Tell me each morning what's on today"), findsOneWidget);
    expect(find.text('7:30 AM'), findsOneWidget);
    expect(find.byKey(_note), findsOneWidget);

    await tester.tap(find.byKey(_time));
    await tester.tap(find.byKey(_switch));
    await tester.pump();

    expect(picks, 1);
    expect(changes, [false]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('off: no time row and no note', (tester) async {
    await pumpAt(
      tester,
      MorningSummarySetting(enabled: false, timeLabel: '7:30 AM'),
    );

    expect(find.byKey(_time), findsNothing);
    expect(find.byKey(_note), findsNothing);
    expect(tester.widget<SettingsRow>(find.byKey(_switch)).onChanged, isNull);
  });
}
