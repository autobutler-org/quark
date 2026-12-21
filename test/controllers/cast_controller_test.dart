import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/cast_controller.dart';
import 'package:quark/models/cast_state.dart';
import 'package:quark/models/slideshow_photo.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart' show CastTarget;

CastState _state({int position = 0, bool playing = true}) => CastState(
  targetId: 'tv',
  targetName: 'TV',
  position: position,
  count: 3,
  playing: playing,
  serial: '',
  relPath: '$position.jpg',
);

void main() {
  test('casts only what a TV can show, from the photo asked for', () async {
    List<({String serial, String relPath})>? sent;
    int? sentStart;
    final c = CastController(
      startCast:
          ({
            required targetId,
            required photos,
            required startIndex,
            required intervalSeconds,
          }) async {
            sent = photos;
            sentStart = startIndex;
            return _state();
          },
    );

    final started = await c.start(
      'tv',
      photos: const [
        SlideshowPhoto(id: 'v', name: 'v.mp4', relPath: 'v.mp4'),
        SlideshowPhoto(id: 'a', name: 'a.jpg', relPath: 'a.jpg', serial: 's'),
        SlideshowPhoto(id: 'phone', name: 'p.jpg'),
        SlideshowPhoto(id: 'b', name: 'b.heic', relPath: 'b.heic'),
      ],
      startIndex: 3,
    );

    expect(started, isTrue);
    expect(sent, [
      (serial: 's', relPath: 'a.jpg'),
      (serial: '', relPath: 'b.heic'),
    ]);
    expect(sentStart, 1);
    expect(c.canCast, isTrue);
  });

  test('a cast that cannot start says why and leaves none running', () async {
    final c = CastController(
      startCast:
          ({
            required targetId,
            required photos,
            required startIndex,
            required intervalSeconds,
          }) async => throw const MessageException('the TV did not answer'),
    );

    expect(await c.start('tv', photos: const []), isFalse);
    expect(c.startError, isA<MessageException>());
    expect(c.startingId, isNull);
    expect(c.current, isNull);
  });

  test('searches once a minute for each Quark, and forgets the last '
      "one's TVs", () async {
    var host = 'a';
    var searches = 0;
    var tvs = const [CastTarget(id: 'tv', name: 'TV')];
    final c = CastController(
      activeHost: () => host,
      loadCurrent: () async => null,
      listTargets: () async {
        searches++;
        return tvs;
      },
    );

    expect(c.canCast, isFalse);
    await c.findTargets();
    await c.findTargets();
    expect(searches, 1);
    expect(c.canCast, isTrue);

    host = 'b';
    tvs = const [];
    await c.findTargets();
    expect(searches, 2);
    expect(c.canCast, isFalse);
  });

  test('a Quark that cannot search has no TVs', () async {
    final c = CastController(
      activeHost: () => 'a',
      loadCurrent: () async => null,
      listTargets: () async => throw const ApiException(404, 'old Quark'),
    );
    await c.findTargets();
    expect(c.canCast, isFalse);
  });

  test('a poll sent before a press cannot undo it', () async {
    final poll = Completer<CastState?>();
    final c = CastController(
      loadCurrent: () => poll.future,
      sendCommand: (action) async => _state(position: 1),
    );
    final polled = c.refreshCurrent();
    await c.next();
    poll.complete(_state());
    await polled;
    expect(c.current?.position, 1);
  });

  test('pauses, resumes, and keeps the cast when a stop fails', () async {
    final sent = <String>[];
    var stopFails = true;
    final c = CastController(
      loadCurrent: () async => _state(),
      sendCommand: (action) async {
        sent.add(action);
        return _state(playing: action == 'resume');
      },
      stopCast: () async {
        if (stopFails) throw const ApiException(500, 'stop');
      },
    );
    await c.refreshCurrent();
    await c.togglePlaying();
    await c.togglePlaying();
    expect(sent, ['pause', 'resume']);

    expect(await c.stop(), isFalse);
    expect(c.current, isNotNull);
    stopFails = false;
    expect(await c.stop(), isTrue);
    expect(c.current, isNull);
    expect(c.error, isNull);
  });
}
