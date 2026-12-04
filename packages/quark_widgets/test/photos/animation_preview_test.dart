import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  Widget preview({bool bounce = false}) => SizedBox(
    width: 300,
    height: 300,
    child: AnimationPreview(
      frameCount: 3,
      frameDelay: const Duration(milliseconds: 100),
      bounce: bounce,
      aspect: 4 / 3,
      frameBuilder: (context, i) =>
          SizedBox(width: 40, height: 30, child: Text('frame $i')),
    ),
  );

  test('bounce plays forward and back without repeating the ends', () {
    expect(AnimationPreview.sequence(4, bounce: true), [0, 1, 2, 3, 2, 1]);
    expect(AnimationPreview.sequence(4, bounce: false), [0, 1, 2, 3]);
  });

  testWidgets('plays the frames in order at the speed', (tester) async {
    await pumpAt(tester, preview(bounce: true));
    final seen = <String>[];
    for (var i = 0; i < 5; i++) {
      seen.add(tester.widget<Text>(find.textContaining('frame')).data!);
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(seen, ['frame 0', 'frame 1', 'frame 2', 'frame 1', 'frame 0']);
    // Paused, it stays on the frame it was showing.
    await tester.tap(find.byKey(const ValueKey('animation_preview_play')));
    final paused = tester.widget<Text>(find.textContaining('frame')).data;
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text(paused!), findsOneWidget);
  });

  testWidgets('starts paused under reduced motion and plays when asked', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await pumpAt(tester, preview());
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('frame 0'), findsOneWidget);
    expect(find.byTooltip('Play the preview'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('animation_preview_play')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('frame 1'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('animation_preview_play')));
  });

  testBothViewports('fits the frame and the button', (tester, size) async {
    await pumpAt(tester, preview(), size: size);
    expect(find.byKey(const ValueKey('animation_preview_play')), findsOne);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('animation_preview_play')));
  });
}
