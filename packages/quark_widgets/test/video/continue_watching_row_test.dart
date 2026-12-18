import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _heist = ContinueWatchingItem(
  id: 'heist',
  title: 'Heist.mp4',
  subtitle: 'Movies',
  position: Duration(minutes: 41),
  duration: Duration(minutes: 118),
);

const _noLength = ContinueWatchingItem(
  id: 'beach',
  title: 'Beach day.mov',
  position: Duration(minutes: 3, seconds: 4),
);

const _longTitle = ContinueWatchingItem(
  id: 'long',
  title:
      'A very long video title that will never fit on one card no matter '
      'how wide the window is.mkv',
  subtitle: 'Shows/Some show/Season 1',
  position: Duration(minutes: 1),
  duration: Duration(minutes: 42),
);

void main() {
  testBothViewports('shows a card per video without overflowing', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      ContinueWatchingRow(
        items: const [_heist, _noLength, _longTitle, _heist],
        onOpen: (_) {},
      ),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(find.text('Continue watching'), findsOneWidget);
    expect(find.text('Heist.mp4'), findsWidgets);
    expect(find.text('Movies'), findsWidgets);
    expect(find.text('About 1 h 17 min left'), findsWidgets);
    // No length known: no bar, and where it stopped instead of what is left.
    expect(find.text('Stopped at 3:04'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNWidgets(3));
    expect(
      tester
          .getSize(find.byKey(const ValueKey('continue_watching_long')))
          .width,
      lessThanOrEqualTo(220),
    );
  });

  testBothViewports('takes no space with nothing to continue', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      ContinueWatchingRow(items: const [], onOpen: (_) {}),
      size: size,
    );

    expect(find.byKey(const ValueKey('continue_watching_row')), findsNothing);
    expect(find.text('Continue watching'), findsNothing);
  });

  testWidgets('tapping a card opens its video', (tester) async {
    final opened = <String>[];
    await pumpAt(
      tester,
      ContinueWatchingRow(
        items: const [_heist, _noLength],
        onOpen: (item) => opened.add(item.id),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('continue_watching_beach')));
    expect(opened, ['beach']);
  });

  testWidgets('a card reads as one button naming the video and the time left', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpAt(
      tester,
      ContinueWatchingRow(items: const [_heist], onOpen: (_) {}),
    );

    expect(
      find.bySemanticsLabel('Heist.mp4, About 1 h 17 min left'),
      findsOneWidget,
    );
    handle.dispose();
  });

  test('progress is the share played, or null without a length', () {
    expect(_heist.progress, closeTo(41 / 118, 1e-9));
    expect(_noLength.progress, isNull);
    const past = ContinueWatchingItem(
      id: 'past',
      title: 'past',
      position: Duration(minutes: 5),
      duration: Duration(minutes: 4),
    );
    expect(past.progress, 1.0);
  });

  testWidgets('supports a Continue listening heading and keyPrefix', (
    tester,
  ) async {
    final opened = <String>[];
    await pumpAt(
      tester,
      ContinueWatchingRow(
        title: 'Continue listening',
        keyPrefix: 'continue_listening',
        items: const [_heist],
        onOpen: (item) => opened.add(item.id),
      ),
    );

    expect(find.text('Continue listening'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('continue_listening_row')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('continue_listening_heist')));
    expect(opened, ['heist']);
  });
}
