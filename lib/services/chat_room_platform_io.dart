import 'package:flutter_webrtc/flutter_webrtc.dart';

/// Why this app can't use voice rooms: never. See the browser's version.
String? get chatRoomUnavailableReason => null;

/// What to add to a peer connection's configuration: nothing in an app.
const Map<String, dynamic> chatRoomConnectionSettings = {};

/// Names [sender], the same each time it is asked for.
String chatRoomSenderId(RTCRtpSender sender) => sender.senderId;

/// Names [receiver], the same each time it is asked for.
String chatRoomReceiverId(RTCRtpReceiver receiver) => receiver.receiverId;

/// Whether a cryptor can be put on [sender] now: always, in an app.
bool chatRoomCanGuard(RTCRtpSender sender) => true;

/// The name a cryptor on [track] shares with any other on the same name. An
/// app's cryptors share nothing, so null.
String? chatRoomCryptorName(MediaStreamTrack? track) => null;
