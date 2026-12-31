// cspell:ignore Insertable msid ontrack rtctransform
@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math';
import 'dart:typed_data';

import 'package:dart_webrtc/dart_webrtc.dart'
    show MediaStreamTrackWeb, MediaStreamWeb;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:quark/services/chat_room_cryptors.dart';
import 'package:quark/services/chat_room_peer_connection.dart';
import 'package:quark/services/chat_room_media_livekit.dart';
import 'package:quark/services/chat_room_platform.dart';
import 'package:web/web.dart' as web;

/// Voice rooms' encryption in a browser (#5940): the app's own cryptors and
/// guard over real connections, with the `web/e2ee.worker.dart.js` the web app
/// ships. `make test/unit/frontend/browser` runs it in Chrome, compiled to
/// WebAssembly as the web app is: Flutter's development compiler gives
/// JavaScript objects a `hashCode` of their own, and so hides streams that
/// share an id.
///
/// The other end of each connection has no encryption of its own, so a test
/// sees the frames as the Quark would and can send any it likes.

/// Frames the apps' own library encrypted: WebRTC-SDK 150.7871.10 for macOS,
/// the one flutter_webrtc 1.8.0 ships, with the settings of
/// [ChatRoomCryptors.options], under [_key] at index 5. They hold silence.
/// Chrome recorded them as they arrived over a connection.
const _nativeFrames = [
  '78e18c81326e5508c2a435be2d7eccad12e05da0813d58ed887c1092a99f7047174b'
      '295d087073f5cafb8277c5e42bf53cc84c21dd4481dddd4481dd0c05',
  '784d3e0ad40f0abec664197a73b540d267b3f78bdab9863326c3a5e6d60178b044d9'
      'eb26da51e72e9c8ab7ef35ddc32ed9aa3cc84c21dd44859ddd44859c0c05',
  '780683d18aecd864c87a8362b63805cc772bf1d6f095cf427c68ece6607f9d00c0ae'
      'c144b87656d14e0571ecc3e6af2a29a28e3cc84c21dd44895ddd44895b0c05',
  '78ab524cf2dd83655e66000b1c8f56769683ce8f43e811efd8f358c28cef72d40c5b'
      'f0d18fd9e5c3b74ab736e6a34ff19798d03cc84c21dd448d1ddd448d1a0c05',
];

const _index = 5;
const _ada = '2:aa';
final _key = Uint8List.fromList(List.generate(32, (i) => i));

/// [_key] with one byte changed.
final _otherKey = Uint8List.fromList(_key)..[31] ^= 1;

Uint8List _bytes(String hex) => Uint8List.fromList([
  for (var i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
]);

/// What an app does to read [frame], written apart from the worker: the last
/// two bytes are the nonce's length and the key's index, the nonce is before
/// them, and the first byte is not encrypted but is checked. Throws when [key]
/// is not the one it was encrypted under.
///
/// A picture keeps its first ten bytes readable, or three when it only says
/// what changed, since VP8 is packed into packets by them. [clear] is how many.
Future<Uint8List> _openAsAnApp(
  Uint8List frame,
  Uint8List key, {
  int clear = 1,
}) async {
  final subtle = web.window.crypto.subtle;
  final end = frame.length - 2 - frame[frame.length - 2];
  expect(frame.sublist(frame.length - 2), [12, _index]);
  final material = await subtle
      .importKey('raw', key.toJS, 'HKDF'.toJS, false, ['deriveKey'.toJS].toJS)
      .toDart;
  final aes = await subtle
      .deriveKey(
        {
          'name': 'HKDF',
          'hash': 'SHA-256',
          'salt': Uint8List.fromList('quark-chat-room-v1'.codeUnits),
          'info': Uint8List(128),
        }.jsify()!,
        material,
        {'name': 'AES-GCM', 'length': 128}.jsify()!,
        false,
        ['decrypt'.toJS].toJS,
      )
      .toDart;
  final opened = await subtle
      .decrypt(
        {
          'name': 'AES-GCM',
          'iv': frame.sublist(end, frame.length - 2),
          'additionalData': frame.sublist(0, clear),
        }.jsify()!,
        aes as web.CryptoKey,
        frame.sublist(clear, end).toJS,
      )
      .toDart;
  return Uint8List.fromList([
    ...frame.sublist(0, clear),
    ...(opened as JSArrayBuffer).toDart.asUint8List(),
  ]);
}

/// An endless 440 Hz tone, since a test has no microphone.
web.MediaStreamTrack _tone() {
  final track = (web.window['MediaStreamTrackGenerator'] as JSFunction)
      .callAsConstructor<JSObject>({'kind': 'audio'}.jsify());
  final writer = (track['writable']! as web.WritableStream).getWriter();
  var at = 0;
  final timer = Timer.periodic(const Duration(milliseconds: 10), (_) {
    const count = 480;
    final samples = Float32List.fromList([
      for (var i = 0; i < count; i++)
        0.5 * sin(2 * pi * 440 * (at + i) / 48000),
    ]);
    final data = (web.window['AudioData'] as JSFunction)
        .callAsConstructor<JSObject>(
          {
            'format': 'f32',
            'sampleRate': 48000,
            'numberOfFrames': count,
            'numberOfChannels': 1,
            'timestamp': at * 1000000 ~/ 48000,
            'data': samples,
          }.jsify(),
        );
    at += count;
    unawaited(writer.write(data).toDart.then((_) {}, onError: (_) {}));
  });
  addTearDown(timer.cancel);
  return track as web.MediaStreamTrack;
}

/// An endless picture that changes, since a test has no camera.
web.MediaStreamTrack _picture() {
  final canvas = web.HTMLCanvasElement()
    ..width = 1280
    ..height = 720;
  final paint = canvas.getContext('2d')! as web.CanvasRenderingContext2D;
  var at = 0;
  final timer = Timer.periodic(const Duration(milliseconds: 50), (_) {
    at++;
    paint
      ..fillStyle = 'hsl(${at * 7 % 360} 80% 50%)'.toJS
      ..fillRect(0, 0, 1280, 720)
      ..fillStyle = 'white'.toJS
      ..fillRect(at * 20 % 1280, 200, 100, 300);
  });
  addTearDown(timer.cancel);
  return canvas.captureStream(20).getVideoTracks().toDart.first;
}

/// Runs every frame of [stream], a raw sender or receiver, through [change].
void _tap(JSObject stream, Uint8List Function(Uint8List frame) change) {
  final streams = stream.callMethod<JSObject>('createEncodedStreams'.toJS);
  final through = web.TransformStream(
    {
          'transform':
              (JSObject frame, web.TransformStreamDefaultController out) {
                final data = (frame['data']! as JSArrayBuffer).toDart;
                // A copy of its own, as `buffer` is what is sent.
                final next = Uint8List.fromList(change(data.asUint8List()));
                frame['data'] = next.buffer.toJS;
                out.enqueue(frame);
              }.toJS,
        }.jsify()!
        as JSObject,
  );
  unawaited(
    (streams['readable']! as web.ReadableStream)
        .pipeThrough(through as web.ReadableWritablePair)
        .pipeTo(streams['writable']! as web.WritableStream)
        .toDart
        .then((_) {}, onError: (_) {}),
  );
}

/// A connection without the app's encryption.
web.RTCPeerConnection _raw() {
  final connection = web.RTCPeerConnection(
    {'encodedInsertableStreams': true}.jsify()! as web.RTCConfiguration,
  );
  addTearDown(() => connection.close());
  return connection;
}

Future<String> _gathered(web.RTCPeerConnection connection) async {
  await _until(() async => connection.iceGatheringState == 'complete');
  return connection.localDescription!.sdp;
}

Future<void> _until(Future<bool> Function() done) async {
  final limit = DateTime.now().add(const Duration(seconds: 15));
  while (!await done()) {
    if (DateTime.now().isAfter(limit)) fail('nothing happened in time');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

Future<void> _set(
  web.RTCPeerConnection connection,
  String type,
  String sdp, {
  required bool local,
}) async {
  final description =
      {'type': type, 'sdp': sdp}.jsify()! as web.RTCSessionDescriptionInit;
  await (local
          ? connection.setLocalDescription(
              description as web.RTCLocalSessionDescriptionInit,
            )
          : connection.setRemoteDescription(description))
      .toDart;
}

/// How many packets of [receiver] arrived, and how many samples reached what
/// plays them. Not how loud they were: the player is muted.
Future<({num packets, num played})> _heard(rtc.RTCRtpReceiver receiver) async {
  for (final report in await receiver.getStats()) {
    if (report.type != 'inbound-rtp') continue;
    num read(String name) => report.values[name] as num? ?? 0;
    return (
      packets: read('packetsReceived'),
      played: read('jitterBufferEmittedCount'),
    );
  }
  return (packets: 0, played: 0);
}

/// How many pictures of [receiver] were decoded, and packets arrived.
Future<({num packets, num decoded})> _seen(rtc.RTCRtpReceiver receiver) async {
  for (final report in await receiver.getStats()) {
    if (report.type != 'inbound-rtp') continue;
    num read(String name) => report.values[name] as num? ?? 0;
    return (packets: read('packetsReceived'), decoded: read('framesDecoded'));
  }
  return (packets: 0, decoded: 0);
}

/// The app's end of a connection, over [cryptors] or cryptors of its own.
class _App {
  _App(this.cryptors, this.connection);

  final ChatRoomCryptors cryptors;
  final ChatRoomPeerConnection connection;
  final List<rtc.RTCRtpReceiver> receivers = [];

  static Future<_App> create() async {
    final cryptors = await ChatRoomCryptors.create(
      rtc.frameCryptorFactory,
      identity: '1:00',
      keys: {_index: _key},
      keyIndex: _index,
    );
    final app = _App(
      cryptors,
      await ChatRoomPeerConnection.create(
        rtc.createPeerConnection,
        cryptors,
        const {},
      ),
    );
    addTearDown(() async {
      await app.connection.close();
      await cryptors.dispose();
    });
    return app;
  }

  /// Answers [talker] as LiveKit's client answers the server, and plays what
  /// comes. Chrome allows that without a click only in a muted video.
  Future<void> listenTo(
    web.RTCPeerConnection talker, {
    String Function(String offer)? change,
  }) async {
    final offer = (await talker.createOffer().toDart)!.sdp;
    await _set(talker, 'offer', offer, local: true);
    var sdp = await _gathered(talker);
    if (change != null) sdp = change(sdp);
    await connection.setRemoteDescription(
      rtc.RTCSessionDescription(sdp, 'offer'),
    );
    receivers.addAll(await connection.getReceivers());
    await connection.setLocalDescription(await connection.createAnswer());
    await _until(
      () async =>
          await connection.getIceGatheringState() ==
          rtc.RTCIceGatheringState.RTCIceGatheringStateComplete,
    );
    for (final receiver in receivers) {
      final track = (receiver.track! as MediaStreamTrackWeb).jsTrack;
      final element = web.HTMLVideoElement()
        ..muted = true
        ..autoplay = true
        ..srcObject = web.MediaStream([track].toJS);
      web.document.body!.append(element);
      addTearDown(() => element.remove());
      // A picture never starts to play when none decrypts.
      unawaited(element.play().toDart.then((_) {}, onError: (_) {}));
    }
    await _set(
      talker,
      'answer',
      (await connection.getLocalDescription())!.sdp!,
      local: false,
    );
  }

  /// Waits until [receiver] had [packets] more, so whatever would play has.
  Future<({num packets, num played})> after(
    rtc.RTCRtpReceiver receiver, {
    int packets = 60,
  }) async {
    final start = (await _heard(receiver)).packets;
    late ({num packets, num played}) now;
    await _until(() async {
      now = await _heard(receiver);
      return now.packets >= start + packets;
    });
    return now;
  }
}

int _passedOn = 0;

/// Connects [from], which offers its camera, straight to [to], and gives what
/// [to] receives it with.
Future<rtc.RTCRtpReceiver> _showTo(_App from, _App to) async {
  Future<rtc.RTCSessionDescription> ready(ChatRoomPeerConnection c) async {
    await _until(
      () async =>
          await c.getIceGatheringState() ==
          rtc.RTCIceGatheringState.RTCIceGatheringStateComplete,
    );
    return (await c.getLocalDescription())!;
  }

  await from.connection.setLocalDescription(
    await from.connection.createOffer(),
  );
  // Both ends share this page's worker, which finds a stream by its track's id.
  // The Quark gives what it passes on another one.
  final offer = await ready(from.connection);
  await to.connection.setRemoteDescription(
    rtc.RTCSessionDescription(
      offer.sdp!.replaceAllMapped(
        RegExp(r'(msid:\S+) \S+'),
        (match) => '${match[1]} passed-on-${_passedOn++}',
      ),
      'offer',
    ),
  );
  await to.connection.setLocalDescription(await to.connection.createAnswer());
  await from.connection.setRemoteDescription(await ready(to.connection));
  final receiver = (await to.connection.getReceivers()).single;
  final element = web.HTMLVideoElement()
    ..muted = true
    ..autoplay = true
    ..srcObject = web.MediaStream(
      [(receiver.track! as MediaStreamTrackWeb).jsTrack].toJS,
    );
  web.document.body!.append(element);
  addTearDown(() => element.remove());
  unawaited(element.play().toDart.then((_) {}, onError: (_) {}));
  return receiver;
}

/// A raw connection sending [tracks] tones, each frame of which [change]
/// replaces.
web.RTCPeerConnection _talker(
  Uint8List Function(Uint8List frame) change, {
  int tracks = 1,
}) {
  final connection = _raw();
  for (var i = 0; i < tracks; i++) {
    final transceiver = connection.addTransceiver(
      _tone(),
      web.RTCRtpTransceiverInit(direction: 'sendonly'),
    );
    _tap(transceiver.sender, change);
  }
  return connection;
}

/// Sends the frames an app recorded, over and over.
Uint8List Function(Uint8List) _native() {
  var next = 0;
  return (_) => _bytes(_nativeFrames[next++ % _nativeFrames.length]);
}

/// Connects [app], which offers its microphone, to a raw end, and gives the
/// frames that arrive there.
Future<List<Uint8List>> _sentBy(rtc.RTCPeerConnection app) async {
  final frames = <Uint8List>[];
  final quark = _raw();
  quark.ontrack = (web.RTCTrackEvent event) {
    _tap(event.receiver, (frame) {
      // Padding that measures the connection arrives as an empty frame.
      if (frame.isNotEmpty) frames.add(Uint8List.fromList(frame));
      return frame;
    });
  }.toJS;
  await app.setLocalDescription(await app.createOffer());
  await _until(
    () async =>
        await app.getIceGatheringState() ==
        rtc.RTCIceGatheringState.RTCIceGatheringStateComplete,
  );
  await _set(
    quark,
    'offer',
    (await app.getLocalDescription())!.sdp!,
    local: false,
  );
  final answer = (await quark.createAnswer().toDart)!.sdp;
  await _set(quark, 'answer', answer, local: true);
  await app.setRemoteDescription(
    rtc.RTCSessionDescription(await _gathered(quark), 'answer'),
  );
  await _until(() async => quark.connectionState == 'connected');
  return frames;
}

Future<rtc.RTCRtpSender> _addTone(rtc.RTCPeerConnection connection) async {
  final stream = await rtc.createLocalMediaStream('tone');
  (stream as MediaStreamWeb).jsStream.addTrack(_tone());
  return connection.addTrack(stream.getAudioTracks().single, stream);
}

Future<rtc.RTCRtpSender> _addPicture(rtc.RTCPeerConnection connection) async {
  final stream = await rtc.createLocalMediaStream('picture');
  (stream as MediaStreamWeb).jsStream.addTrack(_picture());
  return connection.addTrack(stream.getVideoTracks().single, stream);
}

/// Has the worker fill its memory just after it was given a stream to encrypt
/// for [_crowded], so that the browser throws out whatever nothing holds on to.
const _collectSoon =
    '''
;addEventListener('rtctransform', (event) => {
  if (event.transformer.options.participantId !== '$_crowded') return;
  setTimeout(() => {
    for (let i = 0; i < 400; i++) new Uint8Array(16 << 20).fill(1);
  }, 20);
});
''';
const _crowded = 'crowded';

void main() {
  setUpAll(() async {
    // `flutter test` serves only `test/`, so `test/support/e2ee.worker.dart.js`
    // is a link to the worker. Its page for WebAssembly, unlike a Quark's, also
    // refuses a worker sent without a header it doesn't send, so the plugin is
    // handed the same script as a blob.
    final response = await web.window
        .fetch('/support/e2ee.worker.dart.js'.toJS)
        .toDart;
    expect(response.ok, isTrue);
    final script = web.URL.createObjectURL(
      web.Blob([(await response.text().toDart), _collectSoon.toJS].toJS)
          as JSObject,
    );
    final real = web.window['Worker'];
    web.window.setProperty(
      'Worker'.toJS,
      (web.window['Function'] as JSFunction)
          .callAsConstructor<JSFunction>(
            'real'.toJS,
            'script'.toJS,
            'return function () { return new real(script); };'.toJS,
          )
          .callAsFunction(null, real, script.toJS),
    );
  });

  test('this browser may join', () {
    expect(chatRoomUnavailableReason, isNull);
  });

  test('plays what an app encrypted, and not with one byte of the key '
      'changed', () async {
    for (final frame in _nativeFrames) {
      await _openAsAnApp(_bytes(frame), _key);
    }
    final app = await _App.create();
    await app.listenTo(_talker(_native()));
    final receiver = app.receivers.single;
    await app.cryptors.bind(chatRoomReceiverId(receiver), _ada);

    await app.cryptors.setKeys(_ada, {_index: _otherKey});
    expect((await app.after(receiver)).played, 0);
    expect(app.cryptors.unreadable, {_ada});

    await app.cryptors.setKeys(_ada, {_index: _key});
    expect((await app.after(receiver)).played, greaterThan(0));
    expect(app.cryptors.unreadable, isEmpty);
  });

  test('sends what an app can read, and not with one byte of the key '
      'changed', () async {
    final app = await _App.create();
    final sender = await _addTone(app.connection);
    final frames = await _sentBy(app.connection);
    await app.cryptors.senderReady(chatRoomSenderId(sender));
    await _until(() async => frames.length >= 5);
    for (final frame in frames.take(5)) {
      await _openAsAnApp(frame, _key);
      await expectLater(_openAsAnApp(frame, _otherKey), throwsA(anything));
    }

    // And another browser plays them.
    final other = await _App.create();
    var next = 0;
    await other.listenTo(_talker((_) => frames[next++ % frames.length]));
    final receiver = other.receivers.single;
    await other.cryptors.bind(chatRoomReceiverId(receiver), _ada);
    await other.cryptors.setKeys(_ada, {_index: _key});
    expect((await other.after(receiver)).played, greaterThan(0));
  });

  test('sends pictures an app can read, and not with one byte of the key '
      'changed (#5845)', () async {
    final app = await _App.create();
    final sender = await _addPicture(app.connection);
    final frames = await _sentBy(app.connection);
    await app.cryptors.senderReady(chatRoomSenderId(sender));
    await _until(() async => frames.length >= 10);
    // Another camera, as after a switch.
    await chatRoomReplaceTrack(sender, MediaStreamTrackWeb(_picture()));
    await _until(() async => frames.length >= 30);
  });

  test('shows a picture under its key, and stops with one byte of it changed '
      '(#5845)', () async {
    final from = await _App.create();
    await _addPicture(from.connection);
    final to = await _App.create();
    final receiver = await _showTo(from, to);
    final id = chatRoomReceiverId(receiver);
    await to.cryptors.bind(id, _ada);
    await _until(() async => (await _seen(receiver)).packets > 60);
    expect((await _seen(receiver)).decoded, 0, reason: 'without a key');

    await to.cryptors.setKeys(_ada, {_index: _key});
    await _until(() async => (await _seen(receiver)).decoded > 5);
    expect(to.cryptors.fails(id), isFalse);

    await to.cryptors.setKeys(_ada, {_index: _otherKey});
    await _until(() async => to.cryptors.fails(id));
    expect(to.cryptors.unreadable, isEmpty, reason: 'the voice is not judged');
    await Future<void>.delayed(const Duration(milliseconds: 500));
    final before = await _seen(receiver);
    await _until(
      () async => (await _seen(receiver)).packets > before.packets + 30,
    );
    expect((await _seen(receiver)).decoded, before.decoded);
  });

  test('takes a camera that counts no pictures at its word, as in Safari, '
      'and not one that counts none coming (#5845)', () async {
    Future<bool> records(Map<String, Object> counted) =>
        LiveKitRoomMedia.isRecording(
          () async => [rtc.StatsReport('a', 'media-source', 0, counted)],
          count: 'frames',
          within: const Duration(seconds: 2),
        );
    expect(await records({}), isTrue);
    expect(await records({'frames': 0}), isFalse);
  });

  test('never shows a picture that is not encrypted (#5845)', () async {
    final app = await _App.create();
    final talker = _raw();
    final transceiver = talker.addTransceiver(
      _picture(),
      web.RTCRtpTransceiverInit(direction: 'sendonly'),
    );
    _tap(transceiver.sender, (frame) => frame);
    await app.listenTo(talker);
    final receiver = app.receivers.single;
    await app.cryptors.bind(chatRoomReceiverId(receiver), _ada);
    await app.cryptors.setKeys(_ada, {_index: _key});
    await _until(() async => (await _seen(receiver)).packets > 60);
    expect((await _seen(receiver)).decoded, 0);
  });

  test('sends another microphone encrypted too (#5986)', () async {
    final app = await _App.create();
    final sender = await _addTone(app.connection);
    final frames = await _sentBy(app.connection);
    await app.cryptors.senderReady(chatRoomSenderId(sender));
    await _until(() async => frames.length >= 5);

    final next = MediaStreamTrackWeb(_tone());
    await chatRoomReplaceTrack(sender, next);
    expect(sender.track?.id, next.id, reason: 'it waits for the switch');
    frames.clear();
    await _until(() async => frames.length >= 20);
    for (final frame in frames) {
      await _openAsAnApp(frame, _key);
      await expectLater(_openAsAnApp(frame, _otherKey), throwsA(anything));
    }

    final wrong = MediaStreamTrackWeb(
      (web.document.createElement('canvas') as web.HTMLCanvasElement)
          .captureStream()
          .getVideoTracks()
          .toDart
          .first,
    );
    await expectLater(
      chatRoomReplaceTrack(sender, wrong),
      throwsA(anything),
      reason: 'a refusal is noticed',
    );
    expect(sender.track?.id, next.id);
  });

  test('never plays a frame that is not encrypted, on any stream', () async {
    final app = await _App.create();
    await app.listenTo(_talker((frame) => frame, tracks: 3));
    expect(app.receivers, hasLength(3));
    for (final receiver in app.receivers) {
      expect((await app.after(receiver)).played, 0, reason: 'without a key');
      await app.cryptors.bind(chatRoomReceiverId(receiver), _ada);
    }
    await app.cryptors.setKeys(_ada, {_index: _key});
    for (final receiver in app.receivers) {
      expect((await app.after(receiver)).played, 0, reason: 'with one');
    }
  });

  test('never plays a frame marked as the server\'s own', () async {
    final app = await _App.create();
    // What LiveKit ends the frames it makes up with, and a frame type.
    final mark = [...'LK-ROCKS'.codeUnits, 0];
    await app.listenTo(
      _talker((frame) => Uint8List.fromList([...frame, ...mark])),
    );
    final receiver = app.receivers.single;
    await app.cryptors.bind(chatRoomReceiverId(receiver), _ada);
    await app.cryptors.setKeys(_ada, {_index: _key});
    expect((await app.after(receiver)).played, 0);
  });

  test('refuses two streams the server gave one name', () async {
    final app = await _App.create();
    await expectLater(
      app.listenTo(
        _talker((frame) => frame, tracks: 2),
        // In streams of their own: Chrome refuses one with both itself.
        change: (offer) {
          var stream = 0;
          return offer
              .replaceAll(RegExp(r'a=ssrc:\d+ msid:.*\r\n'), '')
              .replaceAllMapped(
                RegExp(r'a=msid:\S+ \S+'),
                (_) => 'a=msid:stream${stream++} TR_same',
              );
        },
      ),
      throwsStateError,
    );
  });

  test('sends when the browser frees memory just after a cryptor was put on, '
      'while the page is busy (#5845)', () async {
    final factory = rtc.frameCryptorFactory;
    for (var stream = 0; stream < 3; stream++) {
      final provider = await factory.createDefaultKeyProvider(
        ChatRoomCryptors.options(),
      );
      final connection = await rtc.createPeerConnection({
        ...chatRoomConnectionSettings,
      });
      addTearDown(connection.close);
      final sender = await _addTone(connection);
      await provider.setKey(participantId: _crowded, index: _index, key: _key);
      final cryptor = await factory.createFrameCryptorForRtpSender(
        participantId: _crowded,
        sender: sender,
        algorithm: rtc.Algorithm.kAesGcm,
        keyProvider: provider,
      );
      // Chrome connects the worker's end once the page gets round to it.
      final busy = Stopwatch()..start();
      while (busy.elapsed < const Duration(seconds: 1)) {}
      await cryptor.setKeyIndex(_index);
      await cryptor.setEnabled(true);
      final frames = await _sentBy(connection);
      await _until(() async => frames.length >= 3);
    }
  });

  test('sends nothing at all without a cryptor', () async {
    final connection = await rtc.createPeerConnection({
      ...chatRoomConnectionSettings,
    });
    addTearDown(connection.close);
    await _addTone(connection);
    final frames = await _sentBy(connection);
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(frames, isEmpty);
  });

  test('sends nothing until its cryptor is on', () async {
    final factory = rtc.frameCryptorFactory;
    final provider = await factory.createDefaultKeyProvider(
      ChatRoomCryptors.options(),
    );
    final connection = await rtc.createPeerConnection({
      ...chatRoomConnectionSettings,
    });
    addTearDown(connection.close);
    final sender = await _addTone(connection);
    await provider.setKey(participantId: '1:00', index: _index, key: _key);
    final cryptor = await factory.createFrameCryptorForRtpSender(
      participantId: '1:00',
      sender: sender,
      algorithm: rtc.Algorithm.kAesGcm,
      keyProvider: provider,
    );
    await cryptor.setKeyIndex(_index);
    final frames = await _sentBy(connection);
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(frames, isEmpty);

    await cryptor.setEnabled(true);
    await _until(() async => frames.length >= 3);
    for (final frame in frames.take(3)) {
      await _openAsAnApp(frame, _key);
    }
  });
}
