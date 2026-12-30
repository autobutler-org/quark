import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:quark/services/chat_room_media.dart';
import 'package:quark/services/chat_room_platform.dart';
import 'package:quark/utils/voice_rooms.dart';

/// The frame encryption of one voice room connection (#5939): one cryptor on
/// every sender and receiver, over a key provider of the app's own.
///
/// LiveKit's `E2EEManager` is not used. It takes `uncryptedMagicBytes` from
/// the server, and frames ending in those bytes play without being decrypted,
/// so a hostile Quark could play sounds into a room. It also attaches a
/// cryptor only to a stream the server calls encrypted. Here [guard] attaches
/// one to every stream whatever the server says, and a cryptor without a key
/// throws its frames away.
///
/// A receiver's keys are set when both its owner's identity ([bind]) and that
/// identity's keys ([setKeys]) are known, in either order.
class ChatRoomCryptors {
  ChatRoomCryptors._(this._factory, this._provider, this._identity);

  /// Makes the cryptors of a connection that sends as [identity] under [keys]
  /// at [keyIndex].
  static Future<ChatRoomCryptors> create(
    FrameCryptorFactory factory, {
    required String identity,
    required ChatRoomKeyRing keys,
    required int keyIndex,
  }) async {
    final cryptors = ChatRoomCryptors._(
      factory,
      await factory.createDefaultKeyProvider(options()),
      identity,
    );
    await cryptors.sendUnder(keys, keyIndex);
    return cryptors;
  }

  /// How frames are encrypted: each sender's own key, never a shared one; no
  /// `uncryptedMagicBytes`; no ratcheting; and nothing passes without a key.
  static KeyProviderOptions options() => KeyProviderOptions(
    sharedKey: false,
    ratchetSalt: Uint8List.fromList('quark-chat-room-v1'.codeUnits),
    ratchetWindowSize: 0,
    failureTolerance: -1,
    keyRingSize: _ringSize,
    discardFrameWhenCryptorNotReady: true,
    keyDerivationAlgorithm: KeyDerivationAlgorithm.kHKDF,
  );

  static const _ringSize = 16;

  final FrameCryptorFactory _factory;
  final KeyProvider _provider;
  final String _identity;
  final _random = Random.secure();

  final Map<String, FrameCryptor> _senders = {};
  final Map<String, FrameCryptor> _receivers = {};
  final Set<String> _names = {};

  /// Whose sound or picture each receiver carries, and the keys of each identity.
  final Map<String, String> _owners = {};
  final Map<String, ChatRoomKeyRing> _rings = {};
  final Set<String> _failing = {};

  /// The receivers that carry a picture (#5845).
  final Set<String> _pictures = {};
  int _keyIndex = 0;
  bool _disposed = false;

  /// Everything that touches the cryptors, one after another.
  Future<void> _queue = Future.value();

  /// The senders whose frames are encrypted, and who waits for one.
  final Set<String> _ready = {};
  final Map<String, Completer<void>> _waiting = {};

  /// The identities whose sound arrives and does not decrypt.
  Set<String> get unreadable => {
    for (final receiver in _failing.difference(_pictures))
      if (_owners[receiver] case final owner? when _rings.containsKey(owner))
        owner,
  };

  /// Whether what arrives at [receiverId] does not decrypt.
  bool fails(String receiverId) => _failing.contains(receiverId);

  Future<T> _inTurn<T>(Future<T> Function() run) {
    final done = _queue.then((_) {
      if (_disposed) throw StateError('the voice room is closed');
      return run();
    });
    _queue = done.then((_) {}, onError: (_) {});
    return done;
  }

  /// Puts a cryptor on every one of [senders] and [receivers] that has none.
  /// Run before any of them can send or play; if it throws, they must not.
  ///
  /// A sender without a track is left for later: it is the unused half of a
  /// stream that is only received, and has nothing to send. Neither a browser
  /// nor Apple's library can put a cryptor on one (#5979). Only the app can
  /// give it a track, which is sent only after another round of this.
  Future<void> guard(
    Iterable<RTCRtpSender> senders,
    Iterable<RTCRtpReceiver> receivers,
  ) => _inTurn(() async {
    for (final sender in senders) {
      final id = chatRoomSenderId(sender);
      if (_senders.containsKey(id) || sender.track == null) continue;
      _claim(chatRoomCryptorName(sender.track));
      final cryptor = await _factory.createFrameCryptorForRtpSender(
        participantId: _identity,
        sender: sender,
        algorithm: Algorithm.kAesGcm,
        keyProvider: _provider,
      );
      cryptor.onFrameCryptorStateChanged = (_, state) {
        if (state != FrameCryptorState.FrameCryptorStateOk) return;
        _ready.add(id);
        _waiting.remove(id)?.complete();
      };
      await _check(cryptor.setKeyIndex(_keyIndex), 'key index');
      await _enable(cryptor);
      _senders[id] = cryptor;
    }
    for (final receiver in receivers) {
      final id = chatRoomReceiverId(receiver);
      if (_receivers.containsKey(id)) continue;
      _claim(chatRoomCryptorName(receiver.track));
      if (receiver.track?.kind == 'video') _pictures.add(id);
      final cryptor = await _factory.createFrameCryptorForRtpReceiver(
        participantId: _slot(id),
        receiver: receiver,
        algorithm: Algorithm.kAesGcm,
        keyProvider: _provider,
      );
      cryptor.onFrameCryptorStateChanged = (_, state) => switch (state) {
        FrameCryptorState.FrameCryptorStateOk => _failing.remove(id),
        FrameCryptorState.FrameCryptorStateDecryptionFailed ||
        FrameCryptorState.FrameCryptorStateMissingKey ||
        FrameCryptorState.FrameCryptorStateInternalError => _failing.add(id),
        _ => false,
      };
      await _enable(cryptor);
      _receivers[id] = cryptor;
    }
  });

  /// Takes [name] for one stream. Two under one name would share a cryptor in
  /// the browser's worker, and with it the keys of whoever came last.
  void _claim(String? name) {
    if (name != null && !_names.add(name)) {
      throw StateError('two voice room streams have the same name');
    }
  }

  /// `setEnabled` answers with the new state on some platforms and with
  /// success on others, which are the same for `true`.
  static Future<void> _enable(FrameCryptor cryptor) =>
      _check(cryptor.setEnabled(true), 'enable');

  static Future<void> _check(Future<bool> done, String what) async {
    if (!await done) throw StateError('voice room encryption: $what failed');
  }

  /// What the key provider calls a receiver's keys. By receiver rather than by
  /// person: a cryptor's name is fixed when it is made, before the server says
  /// whose stream it is, and the server reuses a receiver for someone else.
  static String _slot(String receiverId) => 'receiver:$receiverId';

  /// Says the stream of [receiverId] is [identity]'s, as the server claims. If
  /// it lies, their keys don't decrypt it.
  Future<void> bind(String receiverId, String identity) => _inTurn(() async {
    _owners[receiverId] = identity;
    await _fill(receiverId);
  });

  /// Says the stream of [receiverId] ended.
  Future<void> unbind(String receiverId) => _inTurn(() async {
    _owners.remove(receiverId);
    await _fill(receiverId);
  });

  /// Plays [identity]'s streams under [keys], in place of any before.
  Future<void> setKeys(String identity, ChatRoomKeyRing keys) =>
      _inTurn(() async {
        _rings[identity] = keys;
        await _fillOwnedBy(identity);
      });

  /// Stops playing [identity]'s streams.
  Future<void> removeKeys(String identity) => _inTurn(() async {
    _rings.remove(identity);
    await _fillOwnedBy(identity);
  });

  Future<void> _fillOwnedBy(String identity) async {
    for (final MapEntry(:key, :value) in _owners.entries.toList()) {
      if (value == identity) await _fill(key);
    }
  }

  /// Gives [receiverId]'s slot its owner's keys. A key can't be taken back out
  /// of a provider, so every index without one gets a random key, which
  /// nothing decrypts under.
  Future<void> _fill(String receiverId) async {
    final ring = _rings[_owners[receiverId]] ?? const {};
    for (var index = 0; index < _ringSize; index++) {
      await _setKey(_slot(receiverId), index, ring[index] ?? _noise());
    }
    _failing.remove(receiverId);
  }

  Uint8List _noise() =>
      Uint8List.fromList(List.generate(32, (_) => _random.nextInt(256)));

  Future<void> _setKey(String participantId, int index, Uint8List key) =>
      _check(
        _provider.setKey(participantId: participantId, index: index, key: key),
        'key',
      );

  /// Encrypts what this device sends under [keys] at [keyIndex] from now on.
  Future<void> sendUnder(ChatRoomKeyRing keys, int keyIndex) =>
      _inTurn(() async {
        final key = keys[keyIndex];
        if (key == null) throw StateError('no key at index $keyIndex');
        await _setKey(_identity, keyIndex, key);
        for (final cryptor in _senders.values) {
          await _check(cryptor.setKeyIndex(keyIndex), 'key index');
        }
        _keyIndex = keyIndex;
      });

  /// Completes once [senderId] has sent an encrypted frame, and throws a
  /// [TimeoutException] if it doesn't in time.
  Future<void> senderReady(String senderId) async {
    if (_ready.contains(senderId)) return;
    await (_waiting[senderId] ??= Completer<void>()).future.timeout(
      VoiceRoomConfig.encryptedWithin,
    );
  }

  /// Forgets every key. Call only once the connection is closed: a stream
  /// without its cryptor is one nothing guards.
  Future<void> dispose() async {
    if (_disposed) return;
    await _inTurn(() async {
      _disposed = true;
      for (final cryptor in [..._senders.values, ..._receivers.values]) {
        await cryptor.dispose();
      }
      await _provider.dispose();
    });
  }
}
