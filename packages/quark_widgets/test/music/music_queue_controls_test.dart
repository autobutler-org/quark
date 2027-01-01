import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The queue's transport row: each button calls back, a null callback
/// disables its button, and shuffle and repeat show their state.
void main() {
  const keys = [
    'music_queue_shuffle',
    'music_queue_previous',
    'music_queue_next',
    'music_queue_repeat',
  ];

  testBothViewports('reports each press and fits the viewport', (
    tester,
    size,
  ) async {
    final pressed = <String>[];
    await pumpAt(
      tester,
      Center(
        child: MusicQueueControls(
          shuffle: false,
          repeat: MusicRepeatMode.off,
          onShuffle: () => pressed.add('shuffle'),
          onPrevious: () => pressed.add('previous'),
          onNext: () => pressed.add('next'),
          onRepeat: () => pressed.add('repeat'),
        ),
      ),
      size: size,
    );

    for (final key in keys) {
      await tester.tap(find.byKey(ValueKey(key)));
    }

    expect(pressed, ['shuffle', 'previous', 'next', 'repeat']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a null callback disables its button', (tester) async {
    await pumpAt(
      tester,
      const MusicQueueControls(shuffle: false, repeat: MusicRepeatMode.off),
    );

    for (final key in keys) {
      final button = tester.widget<IconButton>(find.byKey(ValueKey(key)));
      expect(button.onPressed, isNull, reason: key);
    }
  });

  testWidgets('names and lights the shuffle and repeat state', (tester) async {
    await pumpAt(
      tester,
      MusicQueueControls(
        shuffle: true,
        repeat: MusicRepeatMode.one,
        onShuffle: () {},
        onRepeat: () {},
      ),
    );

    expect(find.byTooltip('Shuffle on (S)'), findsOneWidget);
    expect(find.byTooltip('Previous (Shift+←)'), findsOneWidget);
    expect(find.byTooltip('Next (Shift+→)'), findsOneWidget);
    expect(find.byTooltip('Repeat one (R)'), findsOneWidget);
    expect(find.byIcon(QuarkIcons.repeat_one), findsOneWidget);
    final shuffle = tester.widget<IconButton>(
      find.byKey(const ValueKey('music_queue_shuffle')),
    );
    expect(shuffle.isSelected, isTrue);
    expect(shuffle.color, QuarkTokens.dark.primary);
  });

  testWidgets('shows repeat off and all with the repeat glyph', (tester) async {
    for (final (mode, label) in [
      (MusicRepeatMode.off, 'Repeat off (R)'),
      (MusicRepeatMode.all, 'Repeat all (R)'),
    ]) {
      await pumpAt(
        tester,
        MusicQueueControls(shuffle: false, repeat: mode, onRepeat: () {}),
      );
      expect(find.byTooltip(label), findsOneWidget);
      expect(find.byIcon(QuarkIcons.repeat), findsOneWidget);
    }
    expect(find.byTooltip('Shuffle off (S)'), findsOneWidget);
  });

  test('repeat cycles off, all, one, off', () {
    expect(MusicRepeatMode.off.next, MusicRepeatMode.all);
    expect(MusicRepeatMode.all.next, MusicRepeatMode.one);
    expect(MusicRepeatMode.one.next, MusicRepeatMode.off);
  });
}
