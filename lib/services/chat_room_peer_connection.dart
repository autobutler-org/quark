import 'dart:async';

import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:quark/services/chat_room_cryptors.dart';
import 'package:quark/services/chat_room_platform.dart';

/// Makes the platform's peer connection, as flutter_webrtc's
/// `createPeerConnection` does.
typedef CreatePeerConnection =
    Future<RTCPeerConnection> Function(
      Map<String, dynamic> configuration, [
      Map<String, dynamic> constraints,
    ]);

/// A peer connection on which no stream runs unencrypted (#5939), whatever
/// LiveKit or its server does with it.
///
/// WebRTC neither sends nor plays anything before the local description is
/// set, so [setLocalDescription] first has [ChatRoomCryptors] guard every
/// sender and receiver, and fails with the connection if that does.
///
/// It also uses no outside server to find a route ([create] empties
/// `iceServers`), and leaves out of every description the header that tells
/// the Quark, unencrypted, how loud each packet is.
class ChatRoomPeerConnection implements RTCPeerConnection {
  ChatRoomPeerConnection._(this._inner, this._cryptors) {
    _inner
      ..onSignalingState = ((s) => onSignalingState?.call(s))
      ..onConnectionState = ((s) => onConnectionState?.call(s))
      ..onIceGatheringState = ((s) => onIceGatheringState?.call(s))
      ..onIceConnectionState = ((s) => onIceConnectionState?.call(s))
      ..onIceCandidate = ((c) => onIceCandidate?.call(c))
      ..onAddStream = ((s) => onAddStream?.call(s))
      ..onRemoveStream = ((s) => onRemoveStream?.call(s))
      ..onAddTrack = ((s, t) => onAddTrack?.call(s, t))
      ..onRemoveTrack = ((s, t) => onRemoveTrack?.call(s, t))
      ..onDataChannel = ((c) => onDataChannel?.call(c))
      ..onRenegotiationNeeded = (() => onRenegotiationNeeded?.call())
      ..onTrack = ((e) => onTrack?.call(e))
      ..onSelectedCandidatePairChanged = ((p) =>
          onSelectedCandidatePairChanged?.call(p));
  }

  /// Connects through [createInner] with [configuration], guarded by
  /// [cryptors].
  static Future<ChatRoomPeerConnection> create(
    CreatePeerConnection createInner,
    ChatRoomCryptors cryptors,
    Map<String, dynamic> configuration, [
    Map<String, dynamic> constraints = const {},
  ]) async => ChatRoomPeerConnection._(
    await createInner({
      ...configuration,
      ...chatRoomConnectionSettings,
      'iceServers': <Map<String, dynamic>>[],
    }, constraints),
    cryptors,
  );

  final RTCPeerConnection _inner;
  final ChatRoomCryptors _cryptors;

  static final _audioLevel = RegExp(
    r'^a=extmap:\d+(/\w+)? urn:ietf:params:rtp-hdrext:ssrc-audio-level\b.*\r?\n',
    multiLine: true,
  );

  /// [sdp] without the audio level header.
  static String? withoutAudioLevel(String? sdp) =>
      sdp?.replaceAll(_audioLevel, '');

  static RTCSessionDescription _quiet(RTCSessionDescription description) =>
      RTCSessionDescription(
        withoutAudioLevel(description.sdp),
        description.type,
      );

  @override
  Future<RTCSessionDescription> createOffer([
    Map<String, dynamic>? constraints,
  ]) async => _quiet(
    // Left out rather than passed as empty, for the platform's own default.
    constraints == null
        ? await _inner.createOffer()
        : await _inner.createOffer(constraints),
  );

  @override
  Future<RTCSessionDescription> createAnswer([
    Map<String, dynamic>? constraints,
  ]) async => _quiet(
    // Left out rather than passed as empty, for the platform's own default.
    constraints == null
        ? await _inner.createAnswer()
        : await _inner.createAnswer(constraints),
  );

  @override
  Future<void> setLocalDescription(RTCSessionDescription description) async {
    await _cryptors.guard(
      await _inner.getSenders(),
      await _inner.getReceivers(),
    );
    await _inner.setLocalDescription(_quiet(description));
  }

  @override
  void Function(RTCSignalingState state)? onSignalingState;
  @override
  void Function(RTCPeerConnectionState state)? onConnectionState;
  @override
  void Function(RTCIceGatheringState state)? onIceGatheringState;
  @override
  void Function(RTCIceConnectionState state)? onIceConnectionState;
  @override
  void Function(RTCIceCandidate candidate)? onIceCandidate;
  @override
  void Function(MediaStream stream)? onAddStream;
  @override
  void Function(MediaStream stream)? onRemoveStream;
  @override
  void Function(MediaStream stream, MediaStreamTrack track)? onAddTrack;
  @override
  void Function(MediaStream stream, MediaStreamTrack track)? onRemoveTrack;
  @override
  void Function(RTCDataChannel channel)? onDataChannel;
  @override
  void Function()? onRenegotiationNeeded;
  @override
  void Function(RTCTrackEvent event)? onTrack;
  @override
  void Function(RTCIceCandidatePair pair)? onSelectedCandidatePairChanged;

  @override
  RTCSignalingState? get signalingState => _inner.signalingState;

  @override
  Future<RTCSignalingState?> getSignalingState() => _inner.getSignalingState();

  @override
  RTCIceGatheringState? get iceGatheringState => _inner.iceGatheringState;

  @override
  Future<RTCIceGatheringState?> getIceGatheringState() =>
      _inner.getIceGatheringState();

  @override
  RTCIceConnectionState? get iceConnectionState => _inner.iceConnectionState;

  @override
  Future<RTCIceConnectionState?> getIceConnectionState() =>
      _inner.getIceConnectionState();

  @override
  RTCPeerConnectionState? get connectionState => _inner.connectionState;

  @override
  Future<RTCPeerConnectionState?> getConnectionState() =>
      _inner.getConnectionState();

  @override
  Future<void> dispose() => _inner.dispose();

  @override
  Map<String, dynamic> get getConfiguration => _inner.getConfiguration;

  @override
  Future<void> setConfiguration(Map<String, dynamic> configuration) =>
      _inner.setConfiguration({
        ...configuration,
        'iceServers': <Map<String, dynamic>>[],
      });

  @override
  Future<void> addStream(MediaStream stream) => _inner.addStream(stream);

  @override
  Future<void> removeStream(MediaStream stream) => _inner.removeStream(stream);

  @override
  Future<RTCSessionDescription?> getLocalDescription() =>
      _inner.getLocalDescription();

  @override
  Future<RTCSessionDescription?> getRemoteDescription() =>
      _inner.getRemoteDescription();

  @override
  Future<void> setRemoteDescription(RTCSessionDescription description) =>
      _inner.setRemoteDescription(description);

  @override
  Future<void> addCandidate(RTCIceCandidate candidate) =>
      _inner.addCandidate(candidate);

  @override
  Future<List<StatsReport>> getStats([MediaStreamTrack? track]) =>
      _inner.getStats(track);

  @override
  List<MediaStream?> getLocalStreams() => _inner.getLocalStreams();

  @override
  List<MediaStream?> getRemoteStreams() => _inner.getRemoteStreams();

  @override
  Future<RTCDataChannel> createDataChannel(
    String label,
    RTCDataChannelInit dataChannelDict,
  ) => _inner.createDataChannel(label, dataChannelDict);

  @override
  Future<void> restartIce() => _inner.restartIce();

  @override
  Future<void> close() => _inner.close();

  @override
  RTCDTMFSender createDtmfSender(MediaStreamTrack track) =>
      _inner.createDtmfSender(track);

  @override
  Future<List<RTCRtpSender>> getSenders() => _inner.getSenders();

  @override
  Future<List<RTCRtpSender>> get senders => getSenders();

  @override
  Future<List<RTCRtpReceiver>> getReceivers() => _inner.getReceivers();

  @override
  Future<List<RTCRtpReceiver>> get receivers => getReceivers();

  @override
  Future<List<RTCRtpTransceiver>> getTransceivers() => _inner.getTransceivers();

  @override
  Future<List<RTCRtpTransceiver>> get transceivers => getTransceivers();

  @override
  Future<RTCRtpSender> addTrack(
    MediaStreamTrack track, [
    MediaStream? stream,
  ]) =>
      stream == null ? _inner.addTrack(track) : _inner.addTrack(track, stream);

  @override
  Future<bool> removeTrack(RTCRtpSender sender) => _inner.removeTrack(sender);

  @override
  Future<RTCRtpTransceiver> addTransceiver({
    MediaStreamTrack? track,
    RTCRtpMediaType? kind,
    RTCRtpTransceiverInit? init,
  }) =>
      // The interface leaves its defaults to each platform, all of which take
      // null for one that is missing.
      (_inner.addTransceiver as dynamic)(track: track, kind: kind, init: init)
          as Future<RTCRtpTransceiver>;
}
