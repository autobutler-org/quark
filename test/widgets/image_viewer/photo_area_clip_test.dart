import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/image_viewer/photo_area.dart';

/// #3571: a photo paired with a short clip plays it from a button as well as
/// a press-and-hold, and can be muted.
void main() {
  const play = ValueKey('photo_clip_play');
  const mute = ValueKey('photo_clip_mute');

  Future<List<String>> pump(
    WidgetTester tester, {
    bool isLive = true,
    bool ready = true,
    bool playing = false,
    bool muted = false,
  }) async {
    final events = <String>[];
    final pages = PageController();
    addTearDown(pages.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PhotoArea(
            currentPhoto: const SizedBox.expand(),
            pageController: pages,
            currentIndex: 0,
            imageCount: 1,
            onPageChanged: (_) {},
            zoomedIn: false,
            loading: false,
            isLive: isLive,
            liveVideoReady: ready,
            liveVideoPlaying: playing,
            liveVideoMuted: muted,
            onStartLivePlayback: () => events.add('start'),
            onStopLivePlayback: () => events.add('stop'),
            onToggleLiveMute: () => events.add('mute'),
          ),
        ),
      ),
    );
    return events;
  }

  testWidgets('the play button starts a stopped clip', (tester) async {
    final events = await pump(tester);

    await tester.tap(find.byKey(play));

    expect(find.byTooltip('Play clip'), findsOneWidget);
    expect(events, ['start']);
  });

  testWidgets('the same button stops a playing clip', (tester) async {
    final events = await pump(tester, playing: true);

    await tester.tap(find.byKey(play));

    expect(find.byTooltip('Stop clip'), findsOneWidget);
    expect(events, ['stop']);
  });

  testWidgets('play waits for the clip to load, mute does not', (tester) async {
    final events = await pump(tester, ready: false);

    await tester.tap(find.byKey(play));
    await tester.tap(find.byKey(mute));

    expect(events, ['mute']);
  });

  testWidgets('a muted clip offers Unmute', (tester) async {
    await pump(tester, muted: true);

    expect(find.byTooltip('Unmute'), findsOneWidget);
  });

  testWidgets('press-and-hold still plays the clip while held', (tester) async {
    final events = await pump(tester);

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(PhotoArea)),
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    expect(events, ['start']);
    await gesture.up();
  });

  testWidgets('a photo with no clip has no controls', (tester) async {
    await pump(tester, isLive: false);

    expect(find.byKey(play), findsNothing);
    expect(find.byKey(mute), findsNothing);
  });
}
