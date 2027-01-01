// See chat_room_media_livekit.dart for why LiveKit's own insides are used.
// ignore_for_file: implementation_imports, invalid_use_of_internal_member
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:livekit_client/livekit_client.dart';
import 'package:quark/services/chat_room_cryptors.dart';
import 'package:quark/services/chat_room_media.dart';
import 'package:quark/services/chat_room_media_livekit.dart';
import 'package:quark/services/chat_room_platform.dart';
import 'package:quark/utils/voice_rooms.dart';

/// This account's camera in one voice room (#5845).
///
/// Its stream to the Quark is made when it is first turned on and then kept:
/// turning it off gives the camera back and says so, and turning it on again
/// sends the new picture through the same sender. The cryptor belongs to the
/// sender, so it stays, and nothing is negotiated again however often the
/// camera goes on and off. LiveKit's own `restartTrack` does the same but
/// hides a sender that refused the new picture.
class LiveKitRoomCamera {
  /// The camera of [_room], encrypted by [_cryptors]. Calls [_onStopped] when
  /// it went off by itself.
  LiveKitRoomCamera(
    this._room,
    this._cryptors,
    this._onStopped, {
    Future<bool> Function() mayUse = mayUseCamera,
    Future<List<MediaDevice>> Function()? videoInputs,
    Future<rtc.MediaStream> Function(LocalTrackOptions)? createStream,
  }) : _mayUse = mayUse,
       _videoInputs = videoInputs ?? Hardware.instance.videoInputs,
       _createStream = createStream ?? LocalTrack.createStream;

  static const _voiceRoomChannel = MethodChannel(
    'org.autobutler.quark/voice_room',
  );

  static final _deniedPattern = RegExp(
    r'NotAllowedError|PermissionDenied|permission[ _-]denied|'
    r'permission is not granted|deviceAccessDenied|access[ _-]denied|'
    r'not authorized|SecurityException',
    caseSensitive: false,
  );

  final Room _room;
  final ChatRoomCryptors _cryptors;
  final void Function() _onStopped;
  final Future<bool> Function() _mayUse;
  final Future<List<MediaDevice>> Function() _videoInputs;
  final Future<rtc.MediaStream> Function(LocalTrackOptions) _createStream;

  LocalVideoTrack? _track;
  String? _id;
  bool _over = false;

  /// Opening, switching and closing, one after another.
  Future<void> _queue = Future.value();

  /// The camera in use, or null while it is off or not known.
  String? get id => picture == null ? null : _id;

  /// What the camera sees, or null while it is off.
  LocalVideoTrack? get picture =>
      _track == null || _track!.muted ? null : _track;

  /// How the camera is sent: in two sizes, 360p for a small picture and 720p
  /// for a large one, from which the Quark sends each viewer the one they show.
  /// VP8, since it is what every WebRTC library makes and reads.
  static const publishOptions = VideoPublishOptions(
    videoSimulcastLayers: [VideoParametersPresets.h360_169],
  );

  static CameraCaptureOptions _options(String? id) => CameraCaptureOptions(
    cameraPosition: id == ChatRoomCamera.back.id
        ? CameraPosition.back
        : CameraPosition.front,
    deviceId: _isSide(id) ? null : id,
  );

  static bool _isSide(String? id) =>
      id == ChatRoomCamera.front.id || id == ChatRoomCamera.back.id;

  static bool get _isPhone =>
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;

  /// See [ChatRoomMedia.cameras].
  static Future<List<ChatRoomCamera>> list() async {
    final devices = await Hardware.instance.videoInputs();
    if (devices.length < 2) return const [];
    if (_isPhone) return const [ChatRoomCamera.front, ChatRoomCamera.back];
    return [
      for (final (index, device) in devices.indexed)
        ChatRoomCamera(
          id: device.deviceId,
          name: device.label.isEmpty ? 'Camera ${index + 1}' : device.label,
        ),
    ];
  }

  Future<void> _inTurn(Future<void> Function() run) {
    final done = _queue.then((_) => run());
    _queue = done.then((_) {}, onError: (_) {});
    return done;
  }

  /// See [ChatRoomMedia.openCamera].
  Future<void> open(String? id) => _inTurn(() async {
    if (picture == null) await _open(id);
  });

  Future<void> _open(String? id) async {
    final (stream, source) = await _capture(id);
    try {
      if (_over) throw StateError('the voice room is closed');
      final track = _track;
      if (track == null) {
        await _publish(id, stream, source);
      } else {
        await _replace(track, id, stream, source);
      }
      final sender = _track!.sender!;
      await _cryptors.senderReady(chatRoomSenderId(sender));
      // Its pictures are encrypted from here on. In the dark they are replaced
      // with black ones, which even a camera that gives none has.
      source.enabled = true;
      // The plugin doesn't say when a camera can't start. A browser does, but not
      // when the pictures are of a kind WebRTC can't send, as a depth camera's.
      if (!await LiveKitRoomMedia.isRecording(
        sender.getStats,
        count: 'frames',
        within: VoiceRoomConfig.cameraStartsWithin,
      )) {
        throw const ChatRoomCameraFailed(ChatRoomCameraProblem.busy);
      }
      if (_over) throw StateError('the voice room is closed');
    } catch (_) {
      await _stop(stream, source);
      _track?.updateMuted(true, shouldSendSignal: true);
      rethrow;
    }
    _id = id ?? await _defaultId(source);
    _track!.updateMuted(false, shouldSendSignal: true);
  }

  /// Opens the camera [id], dark until its first encrypted frame went out.
  Future<(rtc.MediaStream, rtc.MediaStreamTrack)> _capture(String? id) async {
    if (!await _mayUse()) {
      throw const ChatRoomCameraFailed(ChatRoomCameraProblem.denied);
    }
    final there = await _videoInputs();
    // The plugin would quietly open another one.
    if (id != null && !_isSide(id) && there.every((d) => d.deviceId != id)) {
      throw const ChatRoomCameraFailed(ChatRoomCameraProblem.missing);
    }
    try {
      final stream = await _createStream(_options(id));
      final source = stream.getVideoTracks().first..enabled = false;
      return (stream, source);
    } catch (e) {
      debugPrint('[chat_room_camera_livekit.dart] open: $e');
      throw ChatRoomCameraFailed(problemOf(e, hasCamera: there.isNotEmpty));
    }
  }

  /// Checks or asks for camera permission on native platforms that gate camera
  /// access per app (iOS, Android and macOS), mirroring `openMicrophone`
  /// (#6038). Elsewhere the browser or OS handles it when opening the stream.
  @visibleForTesting
  static Future<bool> mayUseCamera() async {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.iOS &&
            defaultTargetPlatform != TargetPlatform.macOS)) {
      return true;
    }
    try {
      return await _voiceRoomChannel.invokeMethod<bool>(
            'requestCameraPermission',
          ) ??
          true;
    } on MissingPluginException {
      return true;
    }
  }

  /// Which camera the system opened as [source] when none was asked for.
  static Future<String?> _defaultId(rtc.MediaStreamTrack source) async {
    if (_isPhone) return ChatRoomCamera.front.id;
    if (kIsWeb) return chatRoomDeviceOf(source);
    return (await Hardware.instance.videoInputs()).firstOrNull?.deviceId;
  }

  /// What is wrong, from how the platform says it (#5845, #6038). Covers both
  /// browser WebIDL names and native `PlatformException` / OS permission
  /// errors.
  @visibleForTesting
  static ChatRoomCameraProblem problemOf(
    Object error, {
    required bool hasCamera,
  }) {
    final says = error is PlatformException
        ? '${error.code} ${error.message ?? ''} ${error.details ?? ''}'
        : '$error';
    if (_deniedPattern.hasMatch(says)) return ChatRoomCameraProblem.denied;
    if (!hasCamera || says.contains('NotFoundError')) {
      return ChatRoomCameraProblem.missing;
    }
    return ChatRoomCameraProblem.busy;
  }

  Future<void> _publish(
    String? id,
    rtc.MediaStream stream,
    rtc.MediaStreamTrack source,
  ) async {
    final me = _room.localParticipant;
    if (me == null) throw StateError('the voice room is closed');
    final track = LocalVideoTrack(
      TrackSource.camera,
      stream,
      source,
      _options(id),
    )..updateMuted(true);
    _watch(source);
    await me.publishVideoTrack(track, publishOptions: publishOptions);
    _track = track;
  }

  Future<void> _replace(
    LocalVideoTrack track,
    String? id,
    rtc.MediaStream stream,
    rtc.MediaStreamTrack source,
  ) async {
    _watch(source);
    await chatRoomReplaceTrack(track.sender!, source);
    track
      ..currentOptions = _options(id)
      ..updateMediaStreamAndTrack(stream, source);
  }

  /// Notices when [source] stops by itself. In place of LiveKit's own handler,
  /// which would take the stream back from the Quark.
  void _watch(rtc.MediaStreamTrack source) => source.onEnded = () {
    if (identical(source, picture?.mediaStreamTrack)) unawaited(_stopped());
  };

  Future<void> _stopped() async {
    await close();
    if (!_over) _onStopped();
  }

  /// Turns the camera off if the one in use was unplugged.
  Future<void> devicesChanged() async {
    final id = _id;
    if (picture == null || id == null || _isSide(id)) return;
    final there = await Hardware.instance.videoInputs();
    if (id == _id && there.every((d) => d.deviceId != id)) await _stopped();
  }

  /// See [ChatRoomMedia.useCamera].
  Future<void> use(String id) => _inTurn(() async {
    final track = picture;
    if (track == null) throw StateError('the camera is off');
    if (id == _id) return;
    final before = _id;
    // The one before goes first: a phone runs only one at a time. Nobody is
    // told, or the picture would go and come back in everyone's app.
    await _stop(track.mediaStream, track.mediaStreamTrack);
    try {
      await _open(id);
    } catch (_) {
      try {
        await _open(before);
      } catch (_) {
        track.updateMuted(true, shouldSendSignal: true);
        if (!_over) _onStopped();
      }
      rethrow;
    }
  });

  /// See [ChatRoomMedia.closeCamera].
  Future<void> close() => _inTurn(() async {
    final track = _track;
    if (track == null) return;
    if (!track.muted) await _turnOff(track);
    if (_room.localParticipant?.permissions.canPublish ?? false) return;
    // The Quark ended the stream when it took the right to talk, so the next
    // camera needs one of its own.
    _track = null;
    for (final sent in [...?_room.localParticipant?.videoTrackPublications]) {
      await _room.localParticipant!.removePublishedTrack(sent.sid);
    }
  });

  Future<void> _turnOff(LocalVideoTrack track) async {
    track.updateMuted(true, shouldSendSignal: true);
    await _stop(track.mediaStream, track.mediaStreamTrack);
  }

  static Future<void> _stop(
    rtc.MediaStream stream,
    rtc.MediaStreamTrack source,
  ) async {
    source.enabled = false;
    try {
      await source.stop();
      await stream.dispose();
    } catch (e) {
      debugPrint('[chat_room_camera_livekit.dart] stop: $e');
    }
  }

  /// Gives the camera back at once, without telling a Quark that may be gone.
  Future<void> dispose() async {
    _over = true;
    final track = picture;
    if (track != null) await _stop(track.mediaStream, track.mediaStreamTrack);
  }
}
