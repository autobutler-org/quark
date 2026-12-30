import 'package:flutter/foundation.dart';
import 'package:quark/services/chat_room_media_livekit.dart';

/// One person's frame keys by key index (`ChatCrypto.roomKeyIndex`). Each is
/// `ChatCrypto.roomFrameKey` for one version of the channel's key.
typedef ChatRoomKeyRing = Map<int, Uint8List>;

/// Something a [ChatRoomMedia] noticed on its own.
sealed class ChatRoomMediaEvent {
  const ChatRoomMediaEvent();
}

/// The connection dropped, and this [ChatRoomMedia] is over. Joining again
/// needs a new `joinId`.
class ChatRoomMediaDropped extends ChatRoomMediaEvent {
  /// The connection is gone.
  const ChatRoomMediaDropped();
}

/// The Quark took this stay out of the room.
class ChatRoomMediaRemoved extends ChatRoomMediaEvent {
  /// This stay is over.
  const ChatRoomMediaRemoved();
}

/// The Quark now lets this account talk, or no longer does.
class ChatRoomMediaTalkingAllowed extends ChatRoomMediaEvent {
  /// Whether talking is [allowed].
  const ChatRoomMediaTalkingAllowed({required this.allowed});

  /// Whether this account may talk.
  final bool allowed;
}

/// What the app hears right now, worked out from the sound it decrypted.
class ChatRoomMediaHeard extends ChatRoomMediaEvent {
  /// [talking] are making a sound, and [unreadable] arrive but don't decrypt.
  const ChatRoomMediaHeard({required this.talking, required this.unreadable});

  /// The identities making a sound, this account's included.
  final Set<String> talking;

  /// The identities whose sound arrives and does not decrypt under the keys
  /// this app has for them.
  final Set<String> unreadable;
}

/// A microphone was plugged in or removed, or the one in use stopped working.
class ChatRoomMicrophonesChanged extends ChatRoomMediaEvent {
  /// What [ChatRoomMedia.microphones] answers may have changed.
  const ChatRoomMicrophonesChanged();
}

/// One of the system's microphones (#5986).
@immutable
class ChatRoomMicrophone {
  /// The microphone the system knows as [id] and calls [name].
  const ChatRoomMicrophone({required this.id, required this.name});

  /// What the system knows it by, the same after a restart.
  final String id;

  /// What the system calls it.
  final String name;

  @override
  bool operator ==(Object other) =>
      other is ChatRoomMicrophone && other.id == id && other.name == name;

  @override
  int get hashCode => Object.hash(id, name);
}

/// The system would not let the app use the microphone.
class ChatRoomMicrophoneDenied implements Exception {
  /// The microphone was refused.
  const ChatRoomMicrophoneDenied();
}

/// The Quark let the app in, but no sound could travel between them.
class ChatRoomUnreachable implements Exception {
  /// No way was found for the sound.
  const ChatRoomUnreachable();
}

/// The sound of one stay in one voice room (#5939), so `ChatRoomController`
/// needs no WebRTC in a test.
///
/// Nothing plays and nothing is sent without a key: someone is heard only once
/// [setKeys] gave their identity's keys, and the microphone sends only under
/// this account's own.
abstract interface class ChatRoomMedia {
  /// The app's engine, which reports to [onEvent].
  factory ChatRoomMedia(void Function(ChatRoomMediaEvent event) onEvent) =
      LiveKitRoomMedia;

  /// Connects to [url], a Quark address, with [token]. [identity] is this
  /// stay's, sending under [keys] at [keyIndex]. Throws [ChatRoomUnreachable]
  /// when the Quark answers but its sound can't be reached.
  Future<void> connect({
    required Uri url,
    required String token,
    required String identity,
    required ChatRoomKeyRing keys,
    required int keyIndex,
  });

  /// Plays [identity] under [keys], in place of any it had. Only for someone
  /// whose announcement opened.
  Future<void> setKeys(String identity, ChatRoomKeyRing keys);

  /// Stops playing [identity].
  Future<void> removeKeys(String identity);

  /// Sends under [keys] at [keyIndex] from the next frame on.
  Future<void> sendUnder(ChatRoomKeyRing keys, int keyIndex);

  /// The microphones to choose from, without the system's default. Empty where
  /// the app can't switch, and in a browser until the microphone is allowed.
  Future<List<ChatRoomMicrophone>> microphones();

  /// Opens the microphone [id], or the system's default for null, silent until
  /// [setMicrophoneOn]. Returns once its sound is encrypted; one that never is
  /// throws and is closed again. Throws [ChatRoomMicrophoneDenied] when the
  /// system refuses it.
  Future<void> openMicrophone([String? id]);

  /// Moves the open microphone to [id], or to the system's default for null,
  /// as muted or not as it is. Does nothing when that one is in use and still
  /// works. Throws when it can't be opened, and the one before stays in use.
  Future<void> useMicrophone(String? id);

  /// Whether what the microphone hears is sent. Does nothing while closed.
  void setMicrophoneOn(bool on);

  /// Gives the microphone back to the system.
  Future<void> closeMicrophone();

  /// Leaves the room's sound for good.
  Future<void> close();
}
