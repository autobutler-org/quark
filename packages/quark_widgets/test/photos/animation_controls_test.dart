import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  Widget controls(List<String> events, {int frames = 10}) =>
      SingleChildScrollView(
        child: AnimationControls(
          frameCount: frames,
          frameBuilder: (context, i) => ColoredBox(
            color: Color(0xFF000000 + i * 0x101010),
            child: Text('$i'),
          ),
          onReorder: (a, b) => events.add('move $a $b'),
          frameDelay: const Duration(milliseconds: 500),
          onFrameDelayChanged: (d) => events.add('delay'),
          bounce: false,
          onBounceChanged: (b) => events.add('bounce $b'),
        ),
      );

  testWidgets('reports the mode and the speed', (tester) async {
    final events = <String>[];
    await pumpAt(tester, controls(events));
    await tester.tap(find.byKey(const ValueKey('animation_mode_bounce')));
    await tester.tap(find.byKey(const ValueKey('animation_speed')));
    expect(events, ['bounce true', 'delay']);
    expect(find.text('Speed: 0.5 s per photo'), findsOneWidget);
  });

  testWidgets('the strip reports a frame moved', (tester) async {
    final events = <String>[];
    await pumpAt(tester, controls(events, frames: 3));
    tester
        .widget<ReorderableListView>(find.byType(ReorderableListView))
        .onReorderItem!(0, 2);
    expect(events, ['move 0 2']);
  });

  testBothViewports('fits the strip and the controls', (tester, size) async {
    await pumpAt(tester, controls([], frames: 30), size: size);
    expect(find.byKey(const ValueKey('animation_frame_0')), findsOneWidget);
    expect(find.byTooltip('How long each photo shows'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a screen reader hears what the slider sets', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpAt(tester, controls([]));

    expect(find.semantics.byValue('Speed 0.5 seconds per photo'), findsOne);
    semantics.dispose();
  });
}
