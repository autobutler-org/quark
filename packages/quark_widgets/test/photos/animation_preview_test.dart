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

  testWidgets('pauses when disableAnimations turns on while mounted', (
    tester,
  ) async {
    final disableAnimations = ValueNotifier<bool>(false);
    addTearDown(disableAnimations.dispose);

    await pumpAt(
      tester,
      ValueListenableBuilder<bool>(
        valueListenable: disableAnimations,
        builder: (context, disable, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: disable),
          child: child!,
        ),
        child: preview(),
      ),
    );

    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('frame 1'), findsOneWidget);
    expect(find.byTooltip('Pause the preview'), findsOneWidget);

    disableAnimations.value = true;
    await tester.pump();
    expect(find.byTooltip('Play the preview'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('frame 1'), findsOneWidget);
  });

  testWidgets('unrelated theme updates do not reset the frame timer', (
    tester,
  ) async {
    final brightness = ValueNotifier<Brightness>(Brightness.dark);
    addTearDown(brightness.dispose);

    await pumpAt(
      tester,
      ValueListenableBuilder<Brightness>(
        valueListenable: brightness,
        builder: (context, value, child) => Theme(
          data: QuarkTheme.from(
            QuarkThemeColor.classic.tokensFor(value),
            value,
          ),
          child: child!,
        ),
        child: preview(),
      ),
    );

    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('frame 0'), findsOneWidget);

    brightness.value = Brightness.light;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('frame 1'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('animation_preview_play')));
  });

  testWidgets('reuses the frame widget across frames without remounting', (
    tester,
  ) async {
    var mountCount = 0;
    await pumpAt(
      tester,
      SizedBox(
        width: 300,
        height: 300,
        child: AnimationPreview(
          frameCount: 3,
          frameDelay: const Duration(milliseconds: 100),
          bounce: false,
          aspect: 4 / 3,
          frameBuilder: (context, i) =>
              _FrameProbe(frame: i, onMount: () => mountCount++),
        ),
      ),
    );
    expect(find.text('probe 0'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('probe 1'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('probe 2'), findsOneWidget);
    expect(mountCount, 1);

    await tester.tap(find.byKey(const ValueKey('animation_preview_play')));
  });
}

class _FrameProbe extends StatefulWidget {
  const _FrameProbe({required this.frame, required this.onMount});

  final int frame;
  final VoidCallback onMount;

  @override
  State<_FrameProbe> createState() => _FrameProbeState();
}

class _FrameProbeState extends State<_FrameProbe> {
  @override
  void initState() {
    super.initState();
    widget.onMount();
  }

  @override
  Widget build(BuildContext context) =>
      SizedBox(width: 40, height: 30, child: Text('probe ${widget.frame}'));
}
