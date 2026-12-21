import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  CastRemote remote(
    List<String> log, {
    bool isPlaying = true,
    int count = 24,
    String? error,
  }) => CastRemote(
    targetName: 'Living room TV',
    image: null,
    isPlaying: isPlaying,
    position: 2,
    count: count,
    error: error,
    onPlayPause: () => log.add('playPause'),
    onPrevious: () => log.add('previous'),
    onNext: () => log.add('next'),
    onStop: () => log.add('stop'),
  );

  testBothViewports('names the TV and the place in the photos', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      remote([], error: 'The TV did not answer.'),
      size: size,
    );

    expect(find.text('Casting to Living room TV'), findsOneWidget);
    expect(find.text('3 / 24'), findsOneWidget);
    expect(find.text('The TV did not answer.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reports every press', (tester) async {
    final log = <String>[];
    await pumpAt(tester, remote(log));

    for (final key in ['previous', 'play_pause', 'next', 'stop']) {
      await tester.tap(find.byKey(ValueKey('cast_remote_$key')));
    }

    expect(log, ['previous', 'playPause', 'next', 'stop']);
  });

  testWidgets('offers play while paused, and no steps for one photo', (
    tester,
  ) async {
    final log = <String>[];
    await pumpAt(tester, remote(log, isPlaying: false, count: 1));

    expect(find.byTooltip('Play'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('cast_remote_next')));
    expect(log, isEmpty);
  });
}
