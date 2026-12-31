import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:dart_webrtc/dart_webrtc.dart';
// The plugin exports neither class, and only they reach the browser's object.
// ignore_for_file: implementation_imports
import 'package:dart_webrtc/src/rtc_rtp_receiver_impl.dart';
import 'package:dart_webrtc/src/rtc_rtp_sender_impl.dart';
import 'package:quark/utils/voice_rooms.dart';
import 'package:web/web.dart' as web;

/// Whether the plugin encrypts through `RTCRtpScriptTransform`, which it
/// prefers, rather than Chrome's older `createEncodedStreams`.
bool get _hasScriptTransform => web.window.has('RTCRtpScriptTransform');

bool get _hasEncodedStreams {
  final sender = web.window.getProperty<JSObject?>('RTCRtpSender'.toJS);
  return sender
          ?.getProperty<JSObject?>('prototype'.toJS)
          ?.has('createEncodedStreams') ??
      false;
}

/// Why this page can't use voice rooms, or null when it can.
String? get chatRoomUnavailableReason => voiceRoomBrowserProblem(
  isSecure: web.window.isSecureContext,
  canEncrypt: _hasScriptTransform || _hasEncodedStreams,
);

// cspell:ignore Insertable
/// What to add to a peer connection's configuration, so that a stream without
/// a cryptor is silent rather than plain.
///
/// Without it, Chromium lets a stream run by itself soon after it is made. In
/// Chromium 142 (Brave) a transform put on it later is then accepted and never
/// used, and everything passes unencrypted. `createEncodedStreams` works only
/// with it, too. Safari and Firefox don't know it and ignore it.
const chatRoomConnectionSettings = <String, dynamic>{
  'encodedInsertableStreams': true,
};

/// The plugin's own ids are the object's `hashCode`, which is 0 for every
/// JavaScript object: all streams but the first would look like they had a
/// cryptor and run without one. So each object is given a number to keep.
/// Never one used before, since the worker outlives a room and remembers a
/// stream's keys by it.
String _numberOf(JSObject stream) {
  const property = 'quarkRoomStream';
  if (!stream.has(property)) {
    stream.setProperty(property.toJS, '${_streams++}'.toJS);
  }
  return stream.getProperty<JSString>(property.toJS).toDart;
}

int _streams = 0;

/// Names [sender], the same each time it is asked for.
String chatRoomSenderId(RTCRtpSender sender) =>
    _numberOf((sender as RTCRtpSenderWeb).jsRtpSender);

/// Names [receiver], the same each time it is asked for.
String chatRoomReceiverId(RTCRtpReceiver receiver) =>
    _numberOf((receiver as RTCRtpReceiverWeb).jsRtpReceiver);

/// The name a cryptor on [track] shares with any other on the same name: the
/// worker finds cryptors by the track's id, which for a received stream the
/// server picks.
String? chatRoomCryptorName(MediaStreamTrack? track) => track?.id;

/// Has [sender] send [track] in place of what it sent, and throws if it can't.
/// The plugin's own `replaceTrack` doesn't wait to find out.
Future<void> chatRoomReplaceTrack(
  RTCRtpSender sender,
  MediaStreamTrack track,
) => (sender as RTCRtpSenderWeb).jsRtpSender
    .replaceTrack((track as MediaStreamTrackWeb).jsTrack)
    .toDart;

/// The microphone or camera [track] records, by the id the browser lists it under.
String? chatRoomDeviceOf(MediaStreamTrack track) =>
    (track as MediaStreamTrackWeb).jsTrack.getSettings().deviceId;

/// Windows' default microphone, which a browser finds by itself.
String? windowsDefaultMicrophone() => null;
