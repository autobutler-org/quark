import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/cast_controller.dart';
import 'package:quark/controllers/slideshow_controller.dart';
import 'package:quark/models/cast_state.dart';
import 'package:quark/models/slideshow_photo.dart';
import 'package:quark/pages/slideshow_page.dart';
import 'package:quark_widgets/quark_widgets.dart' show CastTarget;

class _SilentMusic implements SlideshowMusic {
  @override
  Future<void> play(List<Uri> tracks) async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> resume() async {}
  @override
  Future<void> stop() async {}
}

/// #4191: a slideshow goes to a TV, and the phone is its remote.
void main() {
  late List<String> log;
  late List<CastTarget> targets;

  setUp(() {
    log = [];
    targets = const [CastTarget(id: 'tv', name: 'Living room TV')];
    CastState state(int position) => CastState(
      targetId: 'tv',
      targetName: 'Living room TV',
      position: position,
      count: 2,
      playing: true,
      serial: '',
      relPath: '$position.jpg',
    );
    var position = 0;
    final before = CastController.instance;
    CastController.instance = CastController(
      activeHost: () => 'quark',
      loadCurrent: () async => null,
      listTargets: () async => targets,
      startCast:
          ({
            required targetId,
            required photos,
            required startIndex,
            required intervalSeconds,
          }) async {
            log.add(
              'start $targetId ${photos.map((p) => p.relPath).join(',')} '
              '@$startIndex ${intervalSeconds}s',
            );
            return state(position = startIndex);
          },
      sendCommand: (action) async {
        log.add(action);
        return state(position = action == 'next' ? position + 1 : position);
      },
      stopCast: () async => log.add('stop'),
    );
    addTearDown(() => CastController.instance = before);
  });

  Future<void> openSlideshow(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: SlideshowPage(
          controller: SlideshowController(
            photos: const [
              SlideshowPhoto(id: 'a', name: 'a.jpg', relPath: 'a.jpg'),
              SlideshowPhoto(id: 'b', name: 'b.jpg', relPath: 'b.jpg'),
            ],
            loadSlide: (_) async => Uint8List(0),
            listMusicAlbums: () async => const [],
            music: _SilentMusic(),
          ),
          keepScreenOn: (_) {},
        ),
      ),
    );
    await tester.pump();
    tester.takeException(); // The empty slide does not decode.
  }

  testWidgets('Cast shows only with a TV on the network', (tester) async {
    targets = const [];
    await CastController.instance.findTargets();
    await openSlideshow(tester);
    expect(find.byKey(const ValueKey('slideshow_cast')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('casting opens the remote, which moves and stops the TV', (
    tester,
  ) async {
    await CastController.instance.findTargets();
    await openSlideshow(tester);

    await tester.tap(find.byKey(const ValueKey('slideshow_cast')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cast_target_tv')));
    await tester.pumpAndSettle();

    expect(find.text('Casting to Living room TV'), findsOneWidget);
    expect(find.text('1 / 2'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('cast_remote_next')));
    await tester.pumpAndSettle();
    expect(find.text('2 / 2'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('cast_remote_stop')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('cast_remote')), findsNothing);
    expect(find.byKey(const ValueKey('slideshow_view')), findsOneWidget);
    expect(log, ['start tv a.jpg,b.jpg @0 5s', 'next', 'stop']);
    tester.takeException();
    await tester.pumpWidget(const SizedBox());
  });
}
