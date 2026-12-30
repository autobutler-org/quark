import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

/// Why this app can't use voice rooms: never. See the browser's version.
String? get chatRoomUnavailableReason => null;

/// What to add to a peer connection's configuration: nothing in an app.
const Map<String, dynamic> chatRoomConnectionSettings = {};

/// Names [sender], the same each time it is asked for.
String chatRoomSenderId(RTCRtpSender sender) => sender.senderId;

/// Names [receiver], the same each time it is asked for.
String chatRoomReceiverId(RTCRtpReceiver receiver) => receiver.receiverId;

/// The name a cryptor on [track] shares with any other on the same name. An
/// app's cryptors share nothing, so null.
String? chatRoomCryptorName(MediaStreamTrack? track) => null;

/// Has [sender] send [track] in place of what it sent, and throws if it can't.
Future<void> chatRoomReplaceTrack(
  RTCRtpSender sender,
  MediaStreamTrack track,
) => sender.replaceTrack(track);

/// The microphone or camera [track] records, which only a browser says.
String? chatRoomDeviceOf(MediaStreamTrack track) => null;

// cspell:words winmm DRVM CONSOLEVOICECOM QUERYFUNCTIONINSTANCEIDSIZE QUERYFUNCTIONINSTANCEID
/// What Windows calls its default microphone for calls, by the id WebRTC lists
/// it under, or null when it doesn't say. WebRTC itself takes the first in its
/// list for the default, which can be any.
String? windowsDefaultMicrophone() {
  if (!Platform.isWindows) return null;
  try {
    return using((arena) {
      final send = DynamicLibrary.open('winmm.dll')
          .lookupFunction<
            Uint32 Function(IntPtr, Uint32, Pointer<Void>, IntPtr),
            int Function(int, int, Pointer<Void>, int)
          >('waveInMessage');
      const mapper = 0xffffffff; // WAVE_MAPPER
      const voiceDefault = 0x2017; // DRVM_MAPPER_CONSOLEVOICECOM_GET
      const idLength = 0x812; // DRV_QUERYFUNCTIONINSTANCEIDSIZE
      const readId = 0x811; // DRV_QUERYFUNCTIONINSTANCEID
      final device = arena<Uint32>();
      final flags = arena<Uint32>();
      if (send(mapper, voiceDefault, device.cast(), flags.address) != 0 ||
          device.value == mapper) {
        return null;
      }
      final bytes = arena<IntPtr>();
      if (send(device.value, idLength, bytes.cast(), 0) != 0) return null;
      final id = arena<Uint8>(bytes.value).cast<Utf16>();
      return send(device.value, readId, id.cast(), bytes.value) == 0
          ? id.toDartString()
          : null;
    });
  } catch (e) {
    debugPrint('[chat_room_platform_io.dart] default microphone: $e');
    return null;
  }
}
