import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Widget;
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
  const ChatRoomMicrophone({
    required this.id,
    required this.name,
    this.isBluetooth = false,
  });

  /// What the system knows it by, the same after a restart.
  final String id;

  /// What the system calls it.
  final String name;

  /// Whether it belongs to a Bluetooth headset, whose sound moves with it on a
  /// phone (#5988).
  final bool isBluetooth;

  @override
  bool operator ==(Object other) =>
      other is ChatRoomMicrophone &&
      other.id == id &&
      other.name == name &&
      other.isBluetooth == isBluetooth;

  @override
  int get hashCode => Object.hash(id, name, isBluetooth);
}

/// Whose cameras are on, and which of them can be seen (#5845). Reported all
/// the time, whether or not it changed.
class ChatRoomMediaSeen extends ChatRoomMediaEvent {
  /// The cameras [on], and those whose pictures are [showing].
  const ChatRoomMediaSeen({required this.on, required this.showing});

  /// The identities whose camera is on, this account's included.
  final Set<String> on;

  /// The identities whose pictures arrive and decrypt right now. One that is
  /// not on the screen anywhere isn't sent, so it isn't among these.
  final Set<String> showing;
}

/// This account's camera stopped by itself, and is now off.
class ChatRoomCameraStopped extends ChatRoomMediaEvent {
  /// It was unplugged, or the system took it away.
  const ChatRoomCameraStopped();
}

/// One of the system's cameras (#5845). A phone has [front] and [back],
/// however many lenses it has.
@immutable
class ChatRoomCamera {
  /// The camera the system knows as [id] and calls [name].
  const ChatRoomCamera({required this.id, required this.name});

  /// The one that faces the person holding the phone.
  static const front = ChatRoomCamera(id: 'user', name: 'Front camera');

  /// The one that faces away from them.
  static const back = ChatRoomCamera(id: 'environment', name: 'Back camera');

  /// What the system knows it by, the same after a restart.
  final String id;

  /// What the system calls it.
  final String name;

  @override
  bool operator ==(Object other) =>
      other is ChatRoomCamera && other.id == id && other.name == name;

  @override
  int get hashCode => Object.hash(id, name);
}

/// Why a camera gives no picture.
enum ChatRoomCameraProblem {
  /// The system would not let the app use it.
  denied,

  /// There is none.
  missing,

  /// There is one, and it doesn't start: another app has it, as a rule.
  busy,
}

/// The camera could not be opened (#5845).
class ChatRoomCameraFailed implements Exception {
  /// It failed because of [problem].
  const ChatRoomCameraFailed(this.problem);

  /// What is wrong.
  final ChatRoomCameraProblem problem;

  @override
  String toString() => 'ChatRoomCameraFailed(${problem.name})';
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

/// The sound and pictures of one stay in one voice room (#5939, #5845), so
/// `ChatRoomController` needs no WebRTC in a test.
///
/// Nothing plays and nothing is sent without a key: someone is heard and seen
/// only once [setKeys] gave their identity's keys, and the microphone and the
/// camera send only under this account's own.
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

  /// Silences everyone, and those still to come, while [paused]: a phone call
  /// has the sound. The microphone is [setMicrophoneOn]'s.
  Future<void> setPaused(bool paused);

  /// Gives the microphone back to the system.
  Future<void> closeMicrophone();

  /// Whether the Quark carries a camera from this account: it may talk, and the
  /// Quark is not one from before #5845.
  bool get allowsCamera;

  /// The id of the camera in use, or null while it is off or not known.
  String? get cameraId;

  /// The cameras to choose from. Empty where there is nothing to choose, and in
  /// a browser without names until the camera is allowed.
  Future<List<ChatRoomCamera>> cameras();

  /// Turns the camera [id] on, or the system's default for null, which on a
  /// phone is the front one. Returns once its picture is sent, encrypted. Throws
  /// [ChatRoomCameraFailed] when it can't be opened, and it is off then.
  Future<void> openCamera([String? id]);

  /// Moves the open camera to [id]. Throws when it can't be opened, and the one
  /// before stays in use.
  Future<void> useCamera(String id);

  /// Turns the camera off and gives it back to the system.
  Future<void> closeCamera();

  /// The picture of [identity], this account's own mirrored, or null when
  /// their camera hasn't been on. It fills its box.
  ///
  /// The Quark sends a picture only while this is on the screen, in the size it
  /// has there. So build it for everyone in [ChatRoomMediaSeen.on], and cover
  /// it while they aren't in [ChatRoomMediaSeen.showing].
  Widget? pictureOf(String identity);

  /// Leaves the room for good.
  Future<void> close();
}
