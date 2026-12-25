import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Covers [SpeakerChimePrompt]: the question, keep, forget and replay
/// callbacks, busy and error states, and narrow and wide layout.
void main() {
  testBothViewports('asks about the chime by name', (tester, size) async {
    await pumpAt(
      tester,
      SpeakerChimePrompt(speakerName: 'Kitchen Speaker', onPlayAgain: () {}),
      size: size,
    );
    expect(
      find.text('Did you hear the chime from Kitchen Speaker?'),
      findsOneWidget,
    );
    expect(find.text('Yes, keep this speaker'), findsOneWidget);
    expect(find.text('No — forget it'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('keep, forget and replay call back', (tester) async {
    final calls = <String>[];
    await pumpAt(
      tester,
      SpeakerChimePrompt(
        speakerName: 'Kitchen Speaker',
        onKeep: () => calls.add('keep'),
        onForget: () => calls.add('forget'),
        onPlayAgain: () => calls.add('replay'),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('speaker_chime_keep')));
    await tester.tap(find.byKey(const ValueKey('speaker_chime_forget')));
    await tester.tap(find.byKey(const ValueKey('speaker_chime_replay')));
    expect(calls, ['keep', 'forget', 'replay']);
  });

  testWidgets('no replay callback hides the button', (tester) async {
    await pumpAt(
      tester,
      const SpeakerChimePrompt(speakerName: 'Kitchen Speaker'),
    );
    expect(find.byKey(const ValueKey('speaker_chime_replay')), findsNothing);
  });

  testWidgets('busy disables the buttons and shows the error', (tester) async {
    final calls = <String>[];
    await pumpAt(
      tester,
      SpeakerChimePrompt(
        speakerName: 'Kitchen Speaker',
        isBusy: true,
        error: "Couldn't forget the speaker.",
        onKeep: () => calls.add('keep'),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('speaker_chime_keep')));
    expect(calls, isEmpty);
    expect(find.byKey(const ValueKey('speaker_chime_busy')), findsOneWidget);
    expect(find.text("Couldn't forget the speaker."), findsOneWidget);
  });
}
