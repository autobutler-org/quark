import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/image_viewer/photo_area.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// #4158: a Live Photo plays on a press and hold or a hover on its badge,
/// and an unplayable one says so.
void main() {
  late int starts;
  late int stops;

  setUp(() => starts = stops = 0);

  Future<void> pumpArea(
    WidgetTester tester, {
    bool ready = true,
    String? unavailable,
  }) async {
    final pages = PageController();
    addTearDown(pages.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PhotoArea(
            currentPhoto: const SizedBox.expand(
              child: ColoredBox(color: Colors.blueGrey),
            ),
            pageController: pages,
            currentIndex: 0,
            imageCount: 1,
            onPageChanged: (_) {},
            zoomedIn: false,
            loading: false,
            isLive: true,
            liveVideoReady: ready,
            liveUnavailableMessage: unavailable,
            liveVideoPlaying: false,
            liveVideoMuted: false,
            onStartLivePlayback: () => starts++,
            onStopLivePlayback: () => stops++,
            onToggleLiveMute: () {},
          ),
        ),
      ),
    );
  }

  testWidgets('a press and hold plays, and letting go stops', (tester) async {
    await pumpArea(tester);

    final press = await tester.startGesture(
      tester.getCenter(find.byType(PhotoArea)),
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    expect(starts, 1);
    expect(stops, 0);

    // Holding on starts nothing more: the motion plays once.
    await tester.pump(const Duration(seconds: 5));
    expect(starts, 1);

    await press.up();
    await tester.pump();
    expect(stops, 1);
  });

  testWidgets('a mouse on the LIVE badge plays, and moving off stops', (
    tester,
  ) async {
    await pumpArea(tester);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(400, 400));
    addTearDown(mouse.removePointer);
    await tester.pump();
    expect(starts, 0);

    await mouse.moveTo(tester.getCenter(find.byType(LiveBadge)));
    await tester.pump();
    expect(starts, 1);
    expect(stops, 0);

    await mouse.moveTo(const Offset(400, 400));
    await tester.pump();
    expect(starts, 1);
    expect(stops, 1);
  });

  testWidgets('nothing plays while the motion loads', (tester) async {
    await pumpArea(tester, ready: false);

    await tester.longPress(find.byType(PhotoArea));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(400, 400));
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.byType(LiveBadge)));
    await tester.pump();

    expect(starts, 0);
    // The clip buttons carry their own tooltips. The badge does not, until
    // the motion is known to be unplayable.
    expect(
      tester.widget<LiveBadge>(find.byType(LiveBadge)).unavailableMessage,
      isNull,
    );
  });

  testWidgets('an unplayable motion disables the badge and says why', (
    tester,
  ) async {
    const message =
        "This browser can't play the motion part of this Live "
        'Photo.';
    await pumpArea(tester, ready: false, unavailable: message);

    expect(find.byTooltip(message), findsOneWidget);
    expect(
      tester.widget<LiveBadge>(find.byType(LiveBadge)).unavailableMessage,
      message,
    );

    await tester.longPress(find.byType(PhotoArea));
    await tester.pump();
    expect(starts, 0);
  });
}
