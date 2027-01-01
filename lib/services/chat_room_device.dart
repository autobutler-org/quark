import 'package:flutter/foundation.dart';
import 'package:quark/services/chat_room_device_stub.dart'
    if (dart.library.io) 'package:quark/services/chat_room_device_phone.dart'
    as platform;

/// Where a room's sound comes out on a phone (#5942).
enum ChatRoomOutput {
  /// The phone's loudspeaker.
  speaker,

  /// The speaker held to the ear.
  earpiece,

  /// Headphones, wired or Bluetooth.
  headset,
}

/// What the device shows of the room it holds, and where the sound goes.
typedef ChatRoomStatus = ({
  String title,
  bool isMuted,
  bool canTalk,
  bool isInside,
  ChatRoomOutput output,
  bool hasHeadset,
});

/// Something the person, or the phone, did outside the app.
sealed class ChatRoomDeviceEvent {
  const ChatRoomDeviceEvent();
}

/// Mute was pressed in the notification.
class ChatRoomDeviceMuted extends ChatRoomDeviceEvent {
  /// Asks for the microphone to be muted or not.
  const ChatRoomDeviceMuted({required this.isMuted});

  /// Whether to mute.
  final bool isMuted;
}

/// Leave was pressed in the notification, or the app was closed from the
/// recents list.
class ChatRoomDeviceLeft extends ChatRoomDeviceEvent {
  /// The room is to be left.
  const ChatRoomDeviceLeft();
}

/// A phone call took the sound, or gave it back.
class ChatRoomDeviceInterrupted extends ChatRoomDeviceEvent {
  /// The room [isInterrupted], or no longer is.
  const ChatRoomDeviceInterrupted({required this.isInterrupted});

  /// Whether something else has the sound.
  final bool isInterrupted;
}

/// What the sound can come out of changed.
class ChatRoomDeviceOutputs extends ChatRoomDeviceEvent {
  /// The phone's speaker is always there; these may not be.
  const ChatRoomDeviceOutputs({
    required this.hasHeadset,
    required this.hasEarpiece,
  });

  /// Whether headphones are plugged in or connected.
  final bool hasHeadset;

  /// Whether the device has an earpiece. A tablet has none.
  final bool hasEarpiece;
}

/// The part of the phone that keeps a voice room going with the screen locked
/// or another app open (#5942): Android's foreground service and its
/// notification, the iPhone's audio session, phone calls, and headphones.
///
/// On a computer or in a browser it does nothing: the room lasts while the
/// window is open.
abstract interface class ChatRoomDevice {
  /// The running platform's, which reports to [onEvent].
  factory ChatRoomDevice(void Function(ChatRoomDeviceEvent event) onEvent) =>
      defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS
      ? platform.createPhoneRoomDevice(onEvent)
      : const NoChatRoomDevice();

  /// Holds the room described by [status], from the join on. Called again
  /// with each change.
  Future<void> show(ChatRoomStatus status);

  /// Lets go of everything [show] took. The sound goes back to the phone once
  /// [soundClosed] is done.
  Future<void> leave({required Future<void> soundClosed});
}

/// The [ChatRoomDevice] of computers and browsers.
class NoChatRoomDevice implements ChatRoomDevice {
  /// Does nothing.
  const NoChatRoomDevice();

  @override
  Future<void> show(ChatRoomStatus status) async {}

  @override
  Future<void> leave({required Future<void> soundClosed}) async {}
}
