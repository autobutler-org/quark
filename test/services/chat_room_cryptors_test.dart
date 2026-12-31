import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:quark/services/chat_room_cryptors.dart';
import 'package:quark/services/chat_room_media_livekit.dart';
import 'package:quark/services/chat_room_peer_connection.dart';

class _Provider implements KeyProvider {
  /// The key at each (participant, index).
  final Map<(String, int), Uint8List> keys = {};
  bool disposed = false;
  bool refuses = false;

  @override
  String get id => 'provider';

  @override
  Future<bool> setKey({
    required String participantId,
    required int index,
    required Uint8List key,
  }) async {
    keys[(participantId, index)] = key;
    return !refuses;
  }

  @override
  Future<void> dispose() async => disposed = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Cryptor extends FrameCryptor {
  _Cryptor(this.participantId);

  @override
  final String participantId;
  bool isEnabled = false;
  int index = 0;
  bool disposed = false;

  void become(FrameCryptorState state) =>
      onFrameCryptorStateChanged?.call(participantId, state);

  @override
  Future<bool> setEnabled(bool enabled) async => isEnabled = enabled;
  @override
  Future<bool> get enabled async => isEnabled;
  @override
  Future<bool> setKeyIndex(int index) async {
    this.index = index;
    return true;
  }

  @override
  Future<int> get keyIndex async => index;
  @override
  Future<void> updateCodec(String codec) async {}
  @override
  Future<void> dispose() async => disposed = true;
}

class _Factory implements FrameCryptorFactory {
  KeyProviderOptions? options;
  final provider = _Provider();
  final Map<String, _Cryptor> made = {};
  bool fails = false;

  @override
  Future<KeyProvider> createDefaultKeyProvider(KeyProviderOptions o) async {
    options = o;
    return provider;
  }

  @override
  Future<FrameCryptor> createFrameCryptorForRtpSender({
    required String participantId,
    required RTCRtpSender sender,
    required Algorithm algorithm,
    required KeyProvider keyProvider,
  }) async {
    // As Apple's library does.
    if (sender.track == null) throw StateError('Invalid frameCryptor');
    return _make(sender.senderId, participantId);
  }

  @override
  Future<FrameCryptor> createFrameCryptorForRtpReceiver({
    required String participantId,
    required RTCRtpReceiver receiver,
    required Algorithm algorithm,
    required KeyProvider keyProvider,
  }) async => _make(receiver.receiverId, participantId);

  _Cryptor _make(String id, String participantId) {
    if (fails) throw StateError('no cryptor');
    expect(made, isNot(contains(id)), reason: 'one cryptor for each stream');
    return made[id] = _Cryptor(participantId);
  }
}

class _Track extends Fake implements MediaStreamTrack {
  _Track([this.kind = 'audio']);
  @override
  final String kind;
}

class _Sender implements RTCRtpSender {
  _Sender(this.senderId) : track = _Track();

  /// The unused half of a stream that is only received.
  _Sender.unused(this.senderId);
  @override
  final String senderId;
  @override
  MediaStreamTrack? track;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Receiver implements RTCRtpReceiver {
  _Receiver(this.receiverId, [String kind = 'audio']) : track = _Track(kind);
  @override
  final String receiverId;
  @override
  final MediaStreamTrack? track;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Connection extends Fake implements RTCPeerConnection {
  _Connection(this.log);

  final List<String> log;
  final List<RTCRtpSender> sending = [];
  final List<RTCRtpReceiver> receiving = [];
  RTCSessionDescription? local;

  @override
  Future<List<RTCRtpSender>> getSenders() async => sending;
  @override
  Future<List<RTCRtpReceiver>> getReceivers() async => receiving;
  @override
  Future<void> setLocalDescription(RTCSessionDescription description) async {
    log.add('local');
    local = description;
  }

  @override
  Future<RTCSessionDescription> createOffer([
    Map<String, dynamic>? constraints,
  ]) async => RTCSessionDescription(_sdp, 'offer');

  @override
  Function(RTCTrackEvent event)? onTrack;
  @override
  set onSignalingState(Function(RTCSignalingState state)? f) {}
  @override
  set onConnectionState(Function(RTCPeerConnectionState state)? f) {}
  @override
  set onIceGatheringState(Function(RTCIceGatheringState state)? f) {}
  @override
  set onIceConnectionState(Function(RTCIceConnectionState state)? f) {}
  @override
  set onIceCandidate(Function(RTCIceCandidate candidate)? f) {}
  @override
  set onAddStream(Function(MediaStream stream)? f) {}
  @override
  set onRemoveStream(Function(MediaStream stream)? f) {}
  @override
  set onAddTrack(Function(MediaStream s, MediaStreamTrack t)? f) {}
  @override
  set onRemoveTrack(Function(MediaStream s, MediaStreamTrack t)? f) {}
  @override
  set onDataChannel(Function(RTCDataChannel channel)? f) {}
  @override
  set onRenegotiationNeeded(Function()? f) {}
  @override
  set onSelectedCandidatePairChanged(Function(RTCIceCandidatePair p)? f) {}
}

const _sdp =
    'v=0\r\n'
    'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
    'a=extmap:1 urn:ietf:params:rtp-hdrext:ssrc-audio-level\r\n'
    'a=extmap:14/sendonly urn:ietf:params:rtp-hdrext:ssrc-audio-level vad=on\r\n'
    'a=extmap:3 http://www.webrtc.org/experiments/rtp-hdrext/abs-send-time\r\n'
    'a=rtpmap:111 opus/48000/2\r\n';

const _ada = '2:aa';
const _bob = '3:bb';

Uint8List _key(int fill) => Uint8List(32)..fillRange(0, 32, fill);

/// Voice rooms' frame encryption (#5939), which fails silently when it is
/// wrong: every stream gets a cryptor before it can run, and no key means no
/// sound.
void main() {
  late _Factory factory;
  late ChatRoomCryptors cryptors;

  setUp(() async {
    factory = _Factory();
    cryptors = await ChatRoomCryptors.create(
      factory,
      identity: '1:00',
      keys: {5: _key(5)},
      keyIndex: 5,
    );
  });

  Uint8List? played(String receiver, int index) =>
      factory.provider.keys[('receiver:$receiver', index)];

  test('each sender has a key of its own, nothing passes without one, nothing '
      'ratchets, and the server\'s magic bytes are not known', () {
    final options = factory.options!;
    expect(options.sharedKey, isFalse);
    expect(options.discardFrameWhenCryptorNotReady, isTrue);
    expect(options.ratchetWindowSize, 0);
    expect(options.uncryptedMagicBytes, isNull);
    expect(options.toJson(), isNot(contains('uncryptedMagicBytes')));
    expect(options.keyRingSize, 16);
  });

  test(
    'a sender is encrypted under this account\'s key at its index',
    () async {
      await cryptors.guard([_Sender('s')], []);
      final cryptor = factory.made['s']!;
      expect(cryptor.isEnabled, isTrue);
      expect(cryptor.participantId, '1:00');
      expect(cryptor.index, 5);
      expect(factory.provider.keys[('1:00', 5)], _key(5));
    },
  );

  // Apple's library makes no cryptor for one, and failing on it left every app
  // unable to answer the Quark, so it heard nobody (#5979).
  test('a stream that is only received is played, and its unused sender is '
      'guarded once it has something to send', () async {
    final unused = _Sender.unused('s');
    await cryptors.guard([unused], [_Receiver('r')]);
    expect(factory.made.keys, ['r']);

    unused.track = _Track();
    await cryptors.guard([unused], [_Receiver('r')]);
    expect(factory.made.keys, ['r', 's']);
    expect(factory.made['s']!.isEnabled, isTrue);
  });

  test('a new key reaches the provider before the sender uses it', () async {
    await cryptors.guard([_Sender('s')], []);
    await cryptors.sendUnder({5: _key(5), 6: _key(6)}, 6);
    expect(factory.provider.keys[('1:00', 6)], _key(6));
    expect(factory.made['s']!.index, 6);

    await cryptors.guard([_Sender('later')], []);
    expect(factory.made['later']!.index, 6);

    await expectLater(cryptors.sendUnder({}, 7), throwsStateError);
    expect(factory.made['s']!.index, 6);
  });

  test('a sender is ready once a frame of its own was encrypted', () async {
    await cryptors.guard([_Sender('a'), _Sender('b')], []);
    var ready = false;
    final wait = cryptors.senderReady('b').then((_) => ready = true);
    factory.made['a']!.become(FrameCryptorState.FrameCryptorStateOk);
    factory.made['b']!.become(FrameCryptorState.FrameCryptorStateMissingKey);
    await pumpEventQueue();
    expect(ready, isFalse);
    factory.made['b']!.become(FrameCryptorState.FrameCryptorStateOk);
    await wait;
    expect(ready, isTrue);
  });

  test('a stream has no key until its owner\'s announcement passed, in either '
      'order', () async {
    await cryptors.guard([], [_Receiver('r'), _Receiver('q')]);
    expect(factory.made['r']!.isEnabled, isTrue);
    expect(played('r', 5), isNull);

    await cryptors.bind('r', _ada);
    expect(played('r', 5), isNot(_key(20)));
    await cryptors.setKeys(_ada, {5: _key(20)});
    expect(played('r', 5), _key(20));

    await cryptors.setKeys(_bob, {5: _key(30)});
    await cryptors.bind('q', _bob);
    expect(played('q', 5), _key(30));
    expect(played('r', 5), _key(20));
  });

  test('a receiver used again for someone else forgets the first', () async {
    await cryptors.guard([], [_Receiver('r')]);
    await cryptors.setKeys(_ada, {4: _key(19), 5: _key(20)});
    await cryptors.setKeys(_bob, {5: _key(30)});
    await cryptors.bind('r', _ada);
    expect(played('r', 4), _key(19));

    await cryptors.bind('r', _bob);
    expect(played('r', 5), _key(30));
    expect(played('r', 4), isNot(_key(19)));

    await cryptors.removeKeys(_bob);
    expect(played('r', 5), isNot(_key(30)));

    await cryptors.bind('r', _ada);
    await cryptors.unbind('r');
    expect(played('r', 5), isNot(_key(20)));
  });

  test('says whose sound does not decrypt, until it does', () async {
    await cryptors.guard([], [_Receiver('r')]);
    final cryptor = factory.made['r']!;
    cryptor.become(FrameCryptorState.FrameCryptorStateMissingKey);
    expect(cryptors.unreadable, isEmpty, reason: 'nobody\'s yet');
    await cryptors.setKeys(_ada, {5: _key(20)});
    await cryptors.bind('r', _ada);
    cryptor.become(FrameCryptorState.FrameCryptorStateDecryptionFailed);
    expect(cryptors.unreadable, {_ada});
    cryptor.become(FrameCryptorState.FrameCryptorStateOk);
    expect(cryptors.unreadable, isEmpty);
  });

  test(
    'a picture that does not decrypt says nothing about the voice',
    () async {
      await cryptors.guard([], [
        _Receiver('sound'),
        _Receiver('camera', 'video'),
      ]);
      await cryptors.setKeys(_ada, {5: _key(20)});
      await cryptors.bind('sound', _ada);
      await cryptors.bind('camera', _ada);
      expect(
        played('camera', 5),
        _key(20),
        reason: 'the same key as the voice',
      );
      final camera = factory.made['camera']!;
      camera.become(FrameCryptorState.FrameCryptorStateDecryptionFailed);
      expect(cryptors.unreadable, isEmpty);
      expect(cryptors.fails('camera'), isTrue);
      camera.become(FrameCryptorState.FrameCryptorStateOk);
      expect(cryptors.fails('camera'), isFalse);
    },
  );

  test('a key the platform refuses is an error, not silence', () async {
    factory.provider.refuses = true;
    await expectLater(cryptors.sendUnder({6: _key(6)}, 6), throwsStateError);
  });

  test('dispose forgets everything', () async {
    await cryptors.guard([_Sender('s')], [_Receiver('r')]);
    await cryptors.dispose();
    expect(factory.made.values.every((c) => c.disposed), isTrue);
    expect(factory.provider.disposed, isTrue);
    await expectLater(cryptors.guard([], []), throwsStateError);
  });

  group('the peer connection', () {
    late List<String> log;
    late _Connection inner;
    late Map<String, dynamic> configuration;
    late ChatRoomPeerConnection connection;

    setUp(() async {
      log = [];
      inner = _Connection(log);
      connection = await ChatRoomPeerConnection.create(
        (c, [constraints = const {}]) async {
          configuration = c;
          return inner;
        },
        cryptors,
        {
          'sdpSemantics': 'unified-plan',
          'iceServers': [
            {'urls': 'stun:evil.example'},
          ],
        },
      );
    });

    test('uses no outside server', () {
      expect(configuration['iceServers'], isEmpty);
      expect(configuration['sdpSemantics'], 'unified-plan');
    });

    test('guards every stream before anything can run', () async {
      inner
        ..sending.add(_Sender('s'))
        ..receiving.add(_Receiver('r'));
      await connection.setLocalDescription(RTCSessionDescription('', 'offer'));
      expect(factory.made.keys, ['s', 'r']);
      expect(factory.made.values.every((c) => c.isEnabled), isTrue);

      inner.receiving.add(_Receiver('r2'));
      await connection.setLocalDescription(RTCSessionDescription('', 'offer'));
      expect(factory.made.keys, ['s', 'r', 'r2']);
    });

    test('does not start a stream it could not guard', () async {
      factory.fails = true;
      inner.receiving.add(_Receiver('r'));
      await expectLater(
        connection.setLocalDescription(RTCSessionDescription('', 'answer')),
        throwsStateError,
      );
      expect(log, isEmpty);
    });

    test('leaves the clear audio level out, and nothing else', () async {
      final offer = await connection.createOffer();
      expect(offer.type, 'offer');
      expect(offer.sdp, isNot(contains('ssrc-audio-level')));
      expect(offer.sdp, contains('abs-send-time'));
      expect('\r\n'.allMatches(offer.sdp!), hasLength(4));

      await connection.setLocalDescription(
        RTCSessionDescription(_sdp, 'offer'),
      );
      expect(inner.local!.sdp, offer.sdp);
    });
  });

  test('someone talks when their decrypted sound is loud enough', () {
    List<StatsReport> level(Object? value) => [
      StatsReport('a', 'codec', 0, {'audioLevel': 1}),
      StatsReport('b', 'inbound-rtp', 0, {'audioLevel': ?value}),
    ];
    bool talks(Object? value) =>
        LiveKitRoomMedia.isTalking(level(value), 'inbound-rtp');
    expect(talks(0.3), isTrue);
    expect(talks('0.3'), isTrue);
    expect(talks(0.001), isFalse);
    expect(talks(null), isFalse);
  });
}
