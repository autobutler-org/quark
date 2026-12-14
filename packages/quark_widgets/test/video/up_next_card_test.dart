import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The up-next card: what plays next, the seconds left and a bar filling
/// toward it, Play now and Cancel reported, and a bar that steps rather
/// than glides under reduced motion.
void main() {
  final countdown = find.byKey(const ValueKey('up_next_countdown'));

  double barValue(WidgetTester tester) => tester
      .widget<LinearProgressIndicator>(
        find.byKey(const ValueKey('up_next_progress')),
      )
      .value!;

  Widget card({
    Duration remaining = const Duration(milliseconds: 6200),
    VoidCallback? onPlayNow,
    VoidCallback? onCancel,
  }) => Align(
    alignment: Alignment.bottomRight,
    child: UpNextCard(
      title: 'A Show With A Rather Long Name · S1 · E3',
      subtitle: 'The Return',
      remaining: remaining,
      countdown: const Duration(seconds: 10),
      onPlayNow: onPlayNow ?? () {},
      onCancel: onCancel ?? () {},
    ),
  );

  testBothViewports('shows the next episode and the seconds left', (
    tester,
    size,
  ) async {
    await pumpAt(tester, card(), size: size);
    await tester.pumpAndSettle();
    expect(find.text('Up next'), findsOneWidget);
    expect(find.text('The Return'), findsOneWidget);
    expect(tester.widget<Text>(countdown).data, 'Playing in 7 s');
    expect(barValue(tester), closeTo(0.38, 0.001));
    expect(
      tester.getSize(find.byKey(const ValueKey('up_next_card'))).width,
      lessThanOrEqualTo(360),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('says it is playing once the countdown is out', (tester) async {
    await pumpAt(tester, card(remaining: const Duration(seconds: -1)));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(countdown).data, 'Playing now');
    expect(barValue(tester), 1.0);
  });

  testWidgets('reports Play now and Cancel', (tester) async {
    final calls = <String>[];
    await pumpAt(
      tester,
      card(
        onPlayNow: () => calls.add('play'),
        onCancel: () => calls.add('cancel'),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('up_next_play_now')));
    await tester.tap(find.byKey(const ValueKey('up_next_cancel')));
    expect(calls, ['play', 'cancel']);
  });

  testWidgets('the bar glides to a new value with motion on', (tester) async {
    await pumpAt(tester, card(remaining: const Duration(seconds: 8)));
    await tester.pumpAndSettle();
    await pumpAt(tester, card(remaining: const Duration(seconds: 4)));
    await tester.pump(UpNextCard.fill ~/ 2);
    final midway = barValue(tester);
    expect(midway, greaterThan(0.2));
    expect(midway, lessThan(0.6));
    await tester.pumpAndSettle();
    expect(barValue(tester), closeTo(0.6, 0.001));
  });

  testWidgets('the bar steps to a new value under reduced motion', (
    tester,
  ) async {
    Future<void> pump(Duration remaining) => pumpAt(
      tester,
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: card(remaining: remaining),
      ),
    );
    await pump(const Duration(seconds: 8));
    await pump(const Duration(seconds: 4));
    expect(barValue(tester), closeTo(0.6, 0.001));
    expect(tester.widget<Text>(countdown).data, 'Playing in 4 s');
  });
}
