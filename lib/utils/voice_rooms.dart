import 'package:quark/utils/error_text.dart';

/// Whether this build has voice rooms (#5939): every app does (#5945), and so
/// does the web app (#5940).
///
/// With it off nothing about rooms shows, and nothing asks the Quark for them.
const voiceRoomsEnabled = true;

/// Why a browser can't use voice rooms (#5940), or null when it can.
///
/// [isSecure] is whether the page may use a microphone: HTTPS or `localhost`.
/// [canEncrypt] is whether the browser lets a page encrypt sound before it is
/// sent. Without that there is no joining: a room is never unencrypted.
String? voiceRoomBrowserProblem({
  required bool isSecure,
  required bool canEncrypt,
}) => !isSecure
    ? Errors.voiceRoomNeedsApp
    : canEncrypt
    ? null
    : Errors.voiceRoomBrowserCantEncrypt;

/// What the message posted to a direct message says when [name] joins its empty
/// voice room (#5944).
String inVoiceText(String name) => '$name is in voice';

/// How voice rooms behave (#5939).
abstract final class VoiceRoomConfig {
  /// The most people in one room, the Quark's `MaxRoomMembers`.
  static const maxPeople = 8;

  /// How long a dropped room is rejoined for before the app gives up.
  static const rejoinFor = Duration(minutes: 2);

  /// The shortest and longest wait before each try at rejoining. Random
  /// between the two, so a room of people doesn't come back all at once.
  static const minRejoinWait = Duration(milliseconds: 500);

  /// See [minRejoinWait].
  static const maxRejoinWait = Duration(seconds: 5);

  /// How long after a failed read of who is in a room it is read again.
  static const readAgainAfter = Duration(seconds: 10);

  /// How long one `joinId` is used. An announcement is refused after 24
  /// hours, so the app starts a new one well before.
  static const renewAfter = Duration(hours: 12);

  /// How long the microphone waits, silent, for its encryption to be ready, and
  /// the camera, dark.
  static const encryptedWithin = Duration(seconds: 10);

  /// How long a microphone that was switched to may take to record something.
  static const microphoneStartsWithin = Duration(seconds: 3);

  /// How long a camera may take to give its first picture (#5845).
  static const cameraStartsWithin = Duration(seconds: 8);

  /// How long a browser gets to show that it counts what a camera records.
  static const browserCountsWithin = Duration(seconds: 1);

  /// How long a picture counts as arriving after its last frame. Longer than
  /// the gaps of a camera in the dark.
  static const pictureLasts = Duration(seconds: 2);

  /// How long a picture nothing shows may go on arriving before the Quark is
  /// told again not to send it. It takes LiveKit's client 1.5 seconds to say so
  /// the first time.
  static const unwantedPictureLasts = Duration(seconds: 3);

  /// How long the phone's sound is held for a room that is still closing.
  static const soundClosedWithin = Duration(seconds: 5);

  /// How often a computer in a room checks whether it slept.
  static const wakeCheckEvery = Duration(seconds: 10);

  /// What a room is called where names are hidden (`chatAlertsHideNames`).
  static const hiddenTitle = 'Voice room';

  /// How often the app looks at who is making a sound.
  static const levelEvery = Duration(milliseconds: 300);

  /// The WebRTC audio level, 0 to 1, above which someone is talking.
  static const talkingLevel = 0.02;
}
