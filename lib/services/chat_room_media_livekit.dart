// cspell:words dynacast
// LiveKit offers no public way to supply the peer connection or the WebSocket,
// and voice rooms need both: the first so no stream runs without encryption,
// the second to sign in to the Quark and hold its certificate to the pin. The
// constructors below are in its `src/`, so pubspec.yaml pins the exact version.
// ignore_for_file: implementation_imports, invalid_use_of_internal_member, experimental_member_use
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show IgnorePointer, Widget;
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:livekit_client/livekit_client.dart';
import 'package:livekit_client/src/core/engine.dart';
import 'package:livekit_client/src/core/signal_client.dart';
import 'package:livekit_client/src/support/websocket.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/chat_room_camera_livekit.dart';
import 'package:quark/services/chat_room_cryptors.dart';
import 'package:quark/services/chat_room_media.dart';
import 'package:quark/services/chat_room_peer_connection.dart';
import 'package:quark/services/chat_room_platform.dart';
import 'package:quark/services/voice_memo_recorder.dart';
import 'package:quark/services/ws_connect_stub.dart'
    if (dart.library.io) 'package:quark/services/ws_connect_io.dart';
import 'package:quark/utils/voice_rooms.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// A voice room's sound and pictures through LiveKit (#5939, #5845), with the
/// app's own encryption ([ChatRoomCryptors], [ChatRoomPeerConnection]) instead
/// of LiveKit's.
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
  LiveKitRoomCamera? _camera;
  String _identity = '';
  Timer? _levels;
  bool _reading = false;
  bool _over = false;
  bool _paused = false;

  /// The microphone in use, as the system knows it: null where the app can't
  /// choose, and in a browser for the default one.
  String? _device;

  /// Whether the microphone in use stopped by itself, as a browser tells.
  bool _microphoneEnded = false;
  StreamSubscription<void>? _devices;

  /// The receiver of each stream being played, its track, and whose it is.
  final Map<String, (rtc.RTCRtpReceiver, rtc.MediaStreamTrack, String)>
  _streams = {};

  /// How many pictures of each stream were decoded, and when that last grew.
  final Map<String, (num, Duration)> _decoded = {};

  /// Since when streams arrive that nothing shows, by [_clock].
  final Map<String, Duration> _unwanted = {};
  final _clock = Stopwatch()..start();

  /// What WebRTC counted on each stream of [kind], `audio` or `video`, by whose
  /// it is.
  @visibleForTesting
  Future<Map<String, Map<dynamic, dynamic>>> streamStats(String kind) async => {
    for (final (receiver, _, owner) in _streams.values.toList())
      if (receiver.track?.kind == kind)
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
      defaultVideoPublishOptions: LiveKitRoomCamera.publishOptions,
      // Nobody is sent a picture they don't show, or a larger one than they
      // do, and nobody sends a size that no one is shown.
      adaptiveStream: true,
      dynacast: true,
      enableFlexFec: false,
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
    _camera = LiveKitRoomCamera(
      room,
      cryptors,
      () => _onEvent(const ChatRoomCameraStopped()),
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
        _decoded.remove(id);
        _unwanted.remove(id);
        unawaited(_quietly(cryptors.unbind(id)));
      });
    await _allowEngine();
    try {
      await room.connect('$url', token, connectOptions: _connectOptions);
    } on MediaConnectException {
      throw const ChatRoomUnreachable();
    }
    if (_over) throw StateError('the voice room is closed');
    _levels = Timer.periodic(VoiceRoomConfig.levelEvery, (_) => _readLevels());
    _devices = Hardware.instance.onDeviceChange.stream.listen((_) {
      _microphonesChanged();
      unawaited(_quietly(_camera!.devicesChanged()));
    });
  }

  void _microphonesChanged() {
    if (!_over) _onEvent(const ChatRoomMicrophonesChanged());
  }

  static const _voiceRoomChannel = MethodChannel(
    'org.autobutler.quark/voice_room',
  );

  static bool get _isPhone =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  /// The id under which a Mac, Linux and Chrome list the default microphone a
  /// second time. Chrome on Windows also lists the one for calls again.
  static const _defaultId = 'default';
  static const _aliases = {'', _defaultId, 'communications'};
  static const _bluetoothGroups = {'bluetooth', 'BluetoothHFP', 'BluetoothLE'};

  @override
  Future<List<ChatRoomMicrophone>> microphones() async {
    if (_isPhone) {
      try {
        final inputs = await _voiceRoomChannel
            .invokeListMethod<Map<Object?, Object?>>('audioInputs');
        if (inputs != null) {
          return [
            for (final (index, input) in inputs.indexed)
              if (input['id'] case final String id when id.isNotEmpty)
                ChatRoomMicrophone(
                  id: id,
                  name: switch (input['name']) {
                    final String name when name.isNotEmpty => name,
                    _ => 'Microphone ${index + 1}',
                  },
                  isBluetooth: input['isBluetooth'] == true,
                ),
          ];
        }
      } on MissingPluginException {
        // Tests without the phone channel fall back to WebRTC enumeration.
      }
    }
    final devices = [
      for (final device in await Hardware.instance.audioInputs())
        if (!_aliases.contains(device.deviceId)) device,
    ];
    // Android lists every physical built-in microphone (`microphone-bottom`,
    // `microphone-back`); offer one built-in microphone on a phone.
    final builtIn = !kIsWeb && defaultTargetPlatform == TargetPlatform.android
        ? (devices
                  .where(
                    (d) =>
                        d.groupId == 'microphone' &&
                        d.deviceId == 'microphone-bottom',
                  )
                  .firstOrNull ??
              devices.where((d) => d.groupId == 'microphone').firstOrNull)
        : null;
    return [
      for (final (index, device)
          in devices
              .where(
                (d) =>
                    builtIn == null ||
                    d.groupId != 'microphone' ||
                    d.deviceId == builtIn.deviceId,
              )
              .indexed)
        ChatRoomMicrophone(
          id: device.deviceId,
          name: builtIn != null && device.deviceId == builtIn.deviceId
              ? 'Built-in microphone'
              : (device.label.isEmpty
                    ? 'Microphone ${index + 1}'
                    : device.label),
          isBluetooth: _isPhone && _bluetoothGroups.contains(device.groupId),
        ),
    ];
  }

  /// What the plugin is to be given for the microphone [id]. Throws when it
  /// isn't there, since the plugin would quietly keep another.
  Future<String?> _deviceFor(String? id) async {
    if (kIsWeb) return id;
    if (_isPhone) {
      if (id == null) return null;
      if (!(await microphones()).any((m) => m.id == id)) {
        throw StateError('the microphone is gone');
      }
      return id;
    }
    final listed = [
      for (final device in await Hardware.instance.audioInputs())
        device.deviceId,
    ];
    if (id == null) {
      final usual = defaultTargetPlatform == TargetPlatform.windows
          ? windowsDefaultMicrophone()
          : _defaultId;
      return listed.contains(usual) ? usual : listed.firstOrNull;
    }
    if (!listed.contains(id)) throw StateError('the microphone is gone');
    return id;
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
    final track = event.track.mediaStreamTrack;
    if (_paused && track.kind == 'audio') track.enabled = false;
    _streams[id] = (receiver, track, owner);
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
  Future<void> openMicrophone([String? id]) async {
    if (!await _mayRecord()) throw const ChatRoomMicrophoneDenied();
    final device = await _deviceFor(id);
    if (_isPhone) await selectAudioInput(device);
    final track = await LocalAudioTrack.create(
      AudioCaptureOptions(deviceId: device),
    );
    // Silence until the first encrypted frame went out.
    track.mediaStreamTrack.enabled = false;
    try {
      _checkMicrophone(track.mediaStreamTrack, device);
      _watch(track.mediaStreamTrack);
      _device = device;
      final me = _room?.localParticipant;
      if (_over || me == null) throw StateError('the voice room is closed');
      _microphone = track;
      await _allowEngine();
      await me.publishAudioTrack(track, publishOptions: _publishOptions);
      await _cryptors!.senderReady(chatRoomSenderId(track.sender!));
    } catch (_) {
      await closeMicrophone();
      await track.stop();
      rethrow;
    }
  }

  /// Throws when a browser opened another microphone than [device], which some
  /// do rather than fail.
  static void _checkMicrophone(rtc.MediaStreamTrack track, String? device) {
    if (kIsWeb && device != null && chatRoomDeviceOf(track) != device) {
      throw StateError('the browser opened another microphone');
    }
  }

  /// Notices when [track], the one in use, stops by itself.
  void _watch(rtc.MediaStreamTrack track) {
    _microphoneEnded = false;
    track.onEnded = () {
      if (!identical(track, _microphone?.mediaStreamTrack)) return;
      _microphoneEnded = true;
      _microphonesChanged();
    };
  }

  @override
  Future<void> useMicrophone(String? id) async {
    final track = _microphone;
    if (track == null) throw StateError('the microphone is closed');
    final device = await _deviceFor(id);
    if (device == _device && !_microphoneEnded) return;
    await (kIsWeb ? _reopen(track, device) : _select(track, device));
    _device = device;
  }

  /// Selects [device] as WebRTC's microphone, or the system's default on a
  /// phone when [device] is null (#5988).
  ///
  /// LiveKit turns off `flutter_webrtc`'s iOS audio-session calls, and
  /// Android's `Helper.selectAudioInput` cannot clear a preferred input back to
  /// null, so phones go through [_voiceRoomChannel] and fall back to
  /// `Helper.selectAudioInput` when that channel isn't registered.
  @visibleForTesting
  static Future<void> selectAudioInput(String? device) async {
    if (_isPhone) {
      try {
        await _voiceRoomChannel.invokeMethod<void>('selectAudioInput', {
          'deviceId': device,
        });
        return;
      } on MissingPluginException {
        if (device == null) return;
      }
    }
    if (device == null) throw StateError('there is no microphone');
    await rtc.Helper.selectAudioInput(device);
  }

  /// Moves WebRTC to [device]. The stream and its encryption stay as they are,
  /// and so does whether [track] is muted.
  Future<void> _select(LocalAudioTrack track, String? device) async {
    final sender = track.sender!;
    await selectAudioInput(device);
    // The plugin doesn't say when the microphone failed to start.
    if (_paused || await isRecording(sender.getStats)) return;
    if (_isPhone || _device != null) await _quietly(selectAudioInput(_device));
    throw StateError('the microphone records nothing');
  }

  /// Opens [device] and has [track]'s sender send it. The encryption belongs
  /// to the sender, so it stays.
  Future<void> _reopen(LocalAudioTrack track, String? device) async {
    final stream = await LocalTrack.createStream(
      AudioCaptureOptions(deviceId: device),
    );
    final before = (track.mediaStream, track.mediaStreamTrack);
    final next = stream.getAudioTracks().first;
    try {
      _checkMicrophone(next, device);
      await moveMicrophone(
        track.sender!,
        from: before.$2,
        to: next,
        onMoved: () {
          if (!identical(track, _microphone)) {
            throw StateError('the microphone was closed');
          }
          track.updateMediaStreamAndTrack(stream, next);
        },
      );
    } catch (_) {
      next.enabled = false;
      await next.stop();
      await stream.dispose();
      rethrow;
    }
    _watch(next);
    await before.$2.stop();
    await before.$1.dispose();
  }

  /// Has [sender] send [to] in place of [from]. [to] is silent until it is
  /// there, and from then on as muted as [from] is by then. [onMoved] runs at
  /// that moment, so that no muting falls between the two.
  @visibleForTesting
  static Future<void> moveMicrophone(
    rtc.RTCRtpSender sender, {
    required rtc.MediaStreamTrack from,
    required rtc.MediaStreamTrack to,
    required void Function() onMoved,
  }) async {
    to.enabled = false;
    await chatRoomReplaceTrack(sender, to);
    onMoved();
    to.enabled = from.enabled;
  }

  /// Whether what [readStats] counts as recorded keeps growing, which it does
  /// for a muted microphone too. Once is not enough, since a black picture may
  /// still be on its way. Given up on after [within]. Safari
  /// doesn't count pictures, so a browser without a count is taken at its word.
  static Future<bool> isRecording(
    Future<List<rtc.StatsReport>> Function() readStats, {
    String count = 'totalSamplesDuration',
    Duration within = VoiceRoomConfig.microphoneStartsWithin,
  }) async {
    var counts = false;
    Future<num> recorded() async {
      final counted = (await readStats())
          .where((report) => report.type == 'media-source')
          .map((report) => num.tryParse('${report.values[count]}'))
          .nonNulls;
      counts |= counted.isNotEmpty;
      return counted.fold<num>(0, (sum, seconds) => sum + seconds);
    }

    final waiting = Stopwatch()..start();
    var last = await recorded();
    var grew = false;
    while (waiting.elapsed < within) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final now = await recorded();
      if (now > last) {
        if (grew) return true;
        grew = true;
        last = now;
      }
      if (kIsWeb &&
          !counts &&
          waiting.elapsed > VoiceRoomConfig.browserCountsWithin) {
        return true;
      }
    }
    return false;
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
  Future<void> setPaused(bool paused) async {
    _paused = paused;
    for (final (_, track, _) in _streams.values) {
      if (track.kind == 'audio') track.enabled = !paused;
    }
    await _allowEngine();
  }

  /// Stops an iPhone's audio engine while paused and starts it again after,
  /// since a phone call takes the session from under it. The engine is the
  /// app's, not this room's, so each room sets it. Does nothing elsewhere.
  Future<void> _allowEngine() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return;
    try {
      await AudioManager.instance.setEngineAvailability(
        AudioEngineAvailability(
          // Refused without the microphone permission.
          isInputAvailable: !_paused && _microphone != null,
          isOutputAvailable: !_paused,
        ),
      );
    } catch (e) {
      debugPrint('[chat_room_media_livekit.dart] engine: $e');
    }
  }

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
      final showing = <String>{};
      for (final MapEntry(key: id, value: (receiver, _, owner))
          in _streams.entries.toList()) {
        final stats = await receiver.getStats();
        if (receiver.track?.kind == 'video') {
          final arrives = _arrives(id, stats);
          _refuse(id, owner, arrives: arrives);
          if (arrives && !_cryptors!.fails(id)) showing.add(owner);
        } else if (isTalking(stats, 'inbound-rtp')) {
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
      final on = {
        for (final person in [...?_room?.remoteParticipants.values])
          if (_cameraOf(person)?.track?.muted == false) person.identity,
        if (_camera?.picture != null) _identity,
      };
      _onEvent(
        ChatRoomMediaSeen(
          on: on,
          showing: on.intersection({...showing, _identity}),
        ),
      );
    } catch (e) {
      debugPrint('[chat_room_media_livekit.dart] levels: $e');
    } finally {
      _reading = false;
    }
  }

  /// Whether pictures of stream [id] were decoded within the last
  /// [VoiceRoomConfig.pictureLasts], by its [stats]. The Quark stops sending
  /// one without a word when the connection is too slow for it.
  bool _arrives(String id, List<rtc.StatsReport> stats) {
    final now = _clock.elapsed;
    final count = stats
        .where((report) => report.type == 'inbound-rtp')
        .map((r) => num.tryParse('${r.values['framesDecoded']}') ?? 0)
        .fold<num>(0, (sum, frames) => sum + frames);
    final (before, since) = _decoded[id] ?? (0, -VoiceRoomConfig.pictureLasts);
    final last = count == before ? since : now;
    _decoded[id] = (count, last);
    return now - last < VoiceRoomConfig.pictureLasts;
  }

  /// Asks again not to be sent stream [id], the camera of [owner], while it
  /// [arrives] though nothing shows it. LiveKit's server drops that request
  /// when it is made as the stream starts, and its client makes it only once,
  /// so a camera nobody looks at would be sent in full for as long as it is on.
  void _refuse(String id, String owner, {required bool arrives}) {
    final sent = _cameraOf(_room?.remoteParticipants[owner]);
    if (!arrives || sent == null || sent.enabled) {
      _unwanted.remove(id);
      return;
    }
    // Pictures go on for a while after they were refused in time.
    final since = _unwanted[id] ??= _clock.elapsed;
    if (_clock.elapsed - since < VoiceRoomConfig.unwantedPictureLasts) return;
    _unwanted.remove(id);
    sent.sendUpdateTrackSettings();
  }

  /// The camera of [person], on or off, once it was on.
  static RemoteTrackPublication<RemoteVideoTrack>? _cameraOf(
    RemoteParticipant? person,
  ) => person?.videoTrackPublications
      .where((sent) => sent.source == TrackSource.camera && sent.track != null)
      .firstOrNull;

  @override
  bool get allowsCamera =>
      _room?.localParticipant?.permissions.canPublishSources.any(
        (source) => source.name == 'CAMERA',
      ) ??
      false;

  @override
  String? get cameraId => _camera?.id;

  @override
  Future<List<ChatRoomCamera>> cameras() => LiveKitRoomCamera.list();

  @override
  Future<void> openCamera([String? id]) async {
    final camera = _camera;
    if (_over || camera == null) throw StateError('the voice room is closed');
    await camera.open(id);
  }

  @override
  Future<void> useCamera(String id) async => _camera?.use(id);

  @override
  Future<void> closeCamera() async => _camera?.close();

  @override
  Widget? pictureOf(String identity) {
    final track = identity == _identity
        ? _camera?.picture
        : _cameraOf(_room?.remoteParticipants[identity])?.track;
    if (track == null) return null;
    // LiveKit zooms this account's own with a touch, which is the tile's.
    return IgnorePointer(
      child: VideoTrackRenderer(
        track,
        fit: VideoViewFit.cover,
        // The size in points rather than pixels: a small picture on a sharp
        // screen is still a small picture.
        adaptiveStreamPixelDensity: const AdaptiveStreamPixelDensity.fixed(1),
      ),
    );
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
    unawaited(_devices?.cancel());
    // Not closeMicrophone(): it negotiates with a server that may be gone.
    final track = _microphone;
    _microphone = null;
    track?.mediaStreamTrack.enabled = false;
    final room = _room;
    _room = null;
    _streams.clear();
    try {
      await _camera?.dispose();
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
