// LiveKit offers no public way to supply the peer connection or the WebSocket,
// and voice rooms need both: the first so no stream runs without encryption,
// the second to sign in to the Quark and hold its certificate to the pin. The
// constructors below are in its `src/`, so pubspec.yaml pins the exact version.
// ignore_for_file: implementation_imports, invalid_use_of_internal_member
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:livekit_client/livekit_client.dart';
import 'package:livekit_client/src/core/engine.dart';
import 'package:livekit_client/src/core/signal_client.dart';
import 'package:livekit_client/src/support/websocket.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/chat_room_cryptors.dart';
import 'package:quark/services/chat_room_media.dart';
import 'package:quark/services/chat_room_peer_connection.dart';
import 'package:quark/services/chat_room_platform.dart';
import 'package:quark/services/voice_memo_recorder.dart';
import 'package:quark/services/ws_connect_stub.dart'
    if (dart.library.io) 'package:quark/services/ws_connect_io.dart';
import 'package:quark/utils/voice_rooms.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// A voice room's sound through LiveKit (#5939), with the app's own encryption
/// ([ChatRoomCryptors], [ChatRoomPeerConnection]) instead of LiveKit's.
///
/// LiveKit's own reconnecting is not used: it keeps the identity, and a new
/// stream under the same keys could repeat a nonce. The first sign of a lost
/// connection ends this engine, and the controller joins again.
///
/// The apps and the web app share it (#5940). What differs in a browser is in
/// `chat_room_platform_web.dart`, and there the session signs in as the page's
/// cookie, since a browser's WebSocket takes no headers.
class LiveKitRoomMedia implements ChatRoomMedia {
  /// Reports to [_onEvent].
  LiveKitRoomMedia(this._onEvent);

  final void Function(ChatRoomMediaEvent event) _onEvent;

  Room? _room;
  EventsListener<RoomEvent>? _listener;
  ChatRoomCryptors? _cryptors;
  LocalAudioTrack? _microphone;
  String _identity = '';
  Timer? _levels;
  bool _reading = false;
  bool _over = false;

  /// The receiver of each stream being played, and whose it is.
  final Map<String, (rtc.RTCRtpReceiver, String)> _streams = {};

  /// What WebRTC counted on each stream being played, by whose it is.
  @visibleForTesting
  Future<Map<String, Map<dynamic, dynamic>>> soundStats() async => {
    for (final (receiver, owner) in _streams.values.toList())
      owner: {
        for (final report in await receiver.getStats())
          if (report.type == 'inbound-rtp') ...report.values,
      },
  };

  static const _connectOptions = ConnectOptions(
    // Empty rather than unset, which would use the list the server sends.
    rtcConfiguration: RTCConfiguration(iceServers: []),
    // The guard relies on sending and receiving each starting with a local
    // description of their own. In a browser LiveKit's single connection would
    // also mix people up: it tells streams apart by `receiverId`, which the
    // plugin makes the same for all of them.
    singlePeerConnection: false,
  );

  static const _publishOptions = AudioPublishOptions(
    // DTX: silence is not sent.
    dtx: true,
    // Redundant audio wraps frames in a format the cryptor doesn't know.
    red: false,
    encoding: AudioEncoding.presetSpeech,
  );

  @override
  Future<void> connect({
    required Uri url,
    required String token,
    required String identity,
    required ChatRoomKeyRing keys,
    required int keyIndex,
  }) async {
    _identity = identity;
    final cryptors = _cryptors = await ChatRoomCryptors.create(
      rtc.frameCryptorFactory,
      identity: identity,
      keys: keys,
      keyIndex: keyIndex,
    );
    const roomOptions = RoomOptions(
      defaultAudioPublishOptions: _publishOptions,
    );
    final room = _room = Room(
      roomOptions: roomOptions,
      engine: Engine(
        connectOptions: _connectOptions,
        roomOptions: roomOptions,
        signalClient: SignalClient(_connectSignal(token)),
        peerConnectionCreate: (configuration, [constraints = const {}]) =>
            ChatRoomPeerConnection.create(
              rtc.createPeerConnection,
              cryptors,
              configuration,
              constraints,
            ),
      ),
    );
    _listener = room.createListener()
      ..on<RoomReconnectingEvent>((_) => _end(const ChatRoomMediaDropped()))
      ..on<RoomResumingEvent>((_) => _end(const ChatRoomMediaDropped()))
      ..on<RoomDisconnectedEvent>(
        (event) => _end(switch (event.reason) {
          DisconnectReason.participantRemoved ||
          DisconnectReason.duplicateIdentity ||
          DisconnectReason.roomDeleted => const ChatRoomMediaRemoved(),
          _ => const ChatRoomMediaDropped(),
        }),
      )
      ..on<ParticipantPermissionsUpdatedEvent>((event) {
        if (event.participant is! LocalParticipant || _over) return;
        _onEvent(
          ChatRoomMediaTalkingAllowed(allowed: event.permissions.canPublish),
        );
      })
      ..on<TrackSubscribedEvent>((event) => unawaited(_onStream(event)))
      ..on<TrackUnsubscribedEvent>((event) {
        final receiver = event.track.receiver;
        if (receiver == null) return;
        final id = chatRoomReceiverId(receiver);
        _streams.remove(id);
        unawaited(_quietly(cryptors.unbind(id)));
      });
    try {
      await room.connect('$url', token, connectOptions: _connectOptions);
    } on MediaConnectException {
      throw const ChatRoomUnreachable();
    }
    if (_over) throw StateError('the voice room is closed');
    _levels = Timer.periodic(VoiceRoomConfig.levelEvery, (_) => _readLevels());
  }

  /// Opens LiveKit's WebSocket through the Quark: signed in with the session,
  /// with the room's [token] in the query, where the Quark looks for it.
  static WebSocketConnector _connectSignal(String token) =>
      (uri, {options, headers, networkOptions}) => _QuarkSocket.connect(
        uri.replace(
          queryParameters: {...uri.queryParameters, 'access_token': token},
        ),
        options ?? const WebSocketEventHandlers(),
      );

  /// Reports [event] and nothing after it: this engine is over.
  void _end(ChatRoomMediaEvent event) {
    if (_over) return;
    _over = true;
    _levels?.cancel();
    _onEvent(event);
  }

  Future<void> _onStream(TrackSubscribedEvent event) async {
    final receiver = event.track.receiver;
    if (receiver == null || _over) return;
    final owner = event.participant.identity;
    final id = chatRoomReceiverId(receiver);
    _streams[id] = (receiver, owner);
    await _quietly(_cryptors!.bind(id, owner));
  }

  /// A stream that can't be given its keys stays silent.
  static Future<void> _quietly(Future<void> done) async {
    try {
      await done;
    } catch (e) {
      debugPrint('[chat_room_media_livekit.dart] stream: $e');
    }
  }

  @override
  Future<void> setKeys(String identity, ChatRoomKeyRing keys) async =>
      _cryptors?.setKeys(identity, keys);

  @override
  Future<void> removeKeys(String identity) async =>
      _cryptors?.removeKeys(identity);

  @override
  Future<void> sendUnder(ChatRoomKeyRing keys, int keyIndex) async =>
      _cryptors?.sendUnder(keys, keyIndex);

  @override
  Future<void> openMicrophone() async {
    if (!await _mayRecord()) throw const ChatRoomMicrophoneDenied();
    final track = await LocalAudioTrack.create(const AudioCaptureOptions());
    // Silence until the first encrypted frame went out.
    track.mediaStreamTrack.enabled = false;
    try {
      final me = _room?.localParticipant;
      if (_over || me == null) throw StateError('the voice room is closed');
      _microphone = track;
      await me.publishAudioTrack(track, publishOptions: _publishOptions);
      await _cryptors!.senderReady(chatRoomSenderId(track.sender!));
    } catch (_) {
      await closeMicrophone();
      await track.stop();
      rethrow;
    }
  }

  /// Asks for the microphone, except in the Linux app, which has no such
  /// question.
  static Future<bool> _mayRecord() async {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.linux) return true;
    final recorder = VoiceMemoRecorder();
    try {
      return await recorder.hasPermission();
    } finally {
      await recorder.dispose();
    }
  }

  @override
  void setMicrophoneOn(bool on) => _microphone?.mediaStreamTrack.enabled = on;

  @override
  Future<void> closeMicrophone() async {
    final track = _microphone;
    if (track == null) return;
    _microphone = null;
    track.mediaStreamTrack.enabled = false;
    final me = _room?.localParticipant;
    for (final published in [...?me?.audioTrackPublications]) {
      try {
        await me!.removePublishedTrack(published.sid);
      } catch (e) {
        debugPrint('[chat_room_media_livekit.dart] unpublish: $e');
      }
    }
    await track.stop();
  }

  /// Works out who is making a sound from what was decrypted here, not from
  /// what the server says about it.
  Future<void> _readLevels() async {
    if (_reading || _over) return;
    _reading = true;
    try {
      final talking = <String>{};
      for (final (receiver, owner) in _streams.values.toList()) {
        if (isTalking(await receiver.getStats(), 'inbound-rtp')) {
          talking.add(owner);
        }
      }
      final sender = _microphone?.sender;
      if (sender != null &&
          (_microphone?.mediaStreamTrack.enabled ?? false) &&
          isTalking(await sender.getStats(), 'media-source')) {
        talking.add(_identity);
      }
      if (_over) return;
      final unreadable = _cryptors!.unreadable;
      _onEvent(
        ChatRoomMediaHeard(
          talking: talking.difference(unreadable),
          unreadable: unreadable,
        ),
      );
    } catch (e) {
      debugPrint('[chat_room_media_livekit.dart] levels: $e');
    } finally {
      _reading = false;
    }
  }

  /// Whether [stats] has a report of [type] louder than
  /// [VoiceRoomConfig.talkingLevel].
  @visibleForTesting
  static bool isTalking(List<rtc.StatsReport> stats, String type) => stats.any(
    (report) =>
        report.type == type &&
        (num.tryParse('${report.values['audioLevel']}') ?? 0) >
            VoiceRoomConfig.talkingLevel,
  );

  @override
  Future<void> close() async {
    _over = true;
    _levels?.cancel();
    // Not closeMicrophone(): it negotiates with a server that may be gone.
    final track = _microphone;
    _microphone = null;
    track?.mediaStreamTrack.enabled = false;
    final room = _room;
    _room = null;
    _streams.clear();
    try {
      await track?.stop();
      await _listener?.dispose();
      await room?.disconnect();
      await room?.dispose();
    } catch (e) {
      debugPrint('[chat_room_media_livekit.dart] close: $e');
    }
    // After the connection: its streams must never outlive their cryptors.
    try {
      await _cryptors?.dispose();
    } catch (e) {
      debugPrint('[chat_room_media_livekit.dart] keys: $e');
    }
  }
}

/// LiveKit's WebSocket over the app's own connection to the Quark.
class _QuarkSocket extends LiveKitWebSocket {
  _QuarkSocket(this._channel, WebSocketEventHandlers handlers) {
    _messages = _channel.stream.listen(
      (data) => handlers.onData?.call(data),
      onError: (Object e) => handlers.onError?.call(e),
      onDone: () {
        if (!isDisposed) handlers.onDispose?.call();
      },
    );
    onDispose(() async {
      await _messages.cancel();
      await _channel.sink.close();
    });
  }

  static Future<LiveKitWebSocket> connect(
    Uri uri,
    WebSocketEventHandlers handlers,
  ) async {
    final session = AppSettings.instance.bearerToken;
    final channel = connectLocalTrustWs(
      uri,
      headers: {if (session != null) 'Authorization': 'Bearer $session'},
    );
    try {
      await channel.ready;
    } catch (e) {
      throw WebSocketException('voice room socket: ${e.runtimeType}', e);
    }
    return _QuarkSocket(channel, handlers);
  }

  final WebSocketChannel _channel;
  late final StreamSubscription<dynamic> _messages;

  @override
  void send(List<int> data) => _channel.sink.add(data);
}
