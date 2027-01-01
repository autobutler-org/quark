// LiveKit marks its audio session API as experimental. pubspec.yaml pins the
// exact version.
// ignore_for_file: experimental_member_use
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:livekit_client/livekit_client.dart';
import 'package:quark/services/chat_room_device.dart';
import 'package:quark/utils/app_log.dart';
import 'package:quark/utils/voice_rooms.dart';

/// Makes the [ChatRoomDevice] of a phone.
ChatRoomDevice createPhoneRoomDevice(
  void Function(ChatRoomDeviceEvent event) onEvent,
) => PhoneChatRoomDevice(onEvent);

/// The phones' [ChatRoomDevice], on the `org.autobutler.quark/voice_room`
/// channel: `VoiceRoomService.kt` on Android and `VoiceRoomChannel.swift` on
/// iOS.
///
/// LiveKit still sets up the phone's audio session and picks the output, but
/// this decides when. Left to itself it lets go of the session on every drop,
/// and a locked iPhone puts an app without one to sleep.
class PhoneChatRoomDevice implements ChatRoomDevice {
  /// Reports to [_onEvent].
  PhoneChatRoomDevice(this._onEvent) {
    channel.setMethodCallHandler(_onCall);
  }

  /// The channel, for tests to stand in for the phone.
  @visibleForTesting
  static const channel = MethodChannel('org.autobutler.quark/voice_room');

  final void Function(ChatRoomDeviceEvent event) _onEvent;

  /// The output, and whether there are headphones, last set up.
  (ChatRoomOutput, bool)? _routed;

  @override
  Future<void> show(ChatRoomStatus status) async {
    final route = (status.output, status.hasHeadset);
    if (route != _routed) {
      _routed = route;
      await _route(status.output, hasHeadset: status.hasHeadset);
    }
    await _call('show', {
      'title': status.title,
      'isMuted': status.isMuted,
      'canTalk': status.canTalk,
      'isInside': status.isInside,
    });
  }

  @override
  Future<void> leave({required Future<void> soundClosed}) async {
    _routed = null;
    await _call('stop');
    try {
      // The session can't be given back while the engine still plays into it.
      await soundClosed.timeout(
        VoiceRoomConfig.soundClosedWithin,
        onTimeout: () {},
      );
      await AudioManager.instance.deactivateAudioSession();
    } catch (e, stack) {
      AppLog.instance.error('Voice room sound not given back', e, stack);
    }
  }

  /// Takes the phone's audio session for a conversation, sounding from
  /// [output].
  Future<void> _route(ChatRoomOutput output, {required bool hasHeadset}) async {
    final toEar = output == ChatRoomOutput.earpiece;
    try {
      await AudioManager.instance.setSpeakerOutputPreferred(
        !toEar,
        // Headphones win over the speaker unless it is forced.
        force: output == ChatRoomOutput.speaker && hasHeadset,
      );
      await AudioManager.instance.setAudioSessionOptions(
        AudioSessionOptions.communication(
          apple: AppleAudioSessionConfiguration(
            category: AppleAudioCategory.playAndRecord,
            categoryOptions: {
              AppleAudioCategoryOption.allowBluetooth,
              AppleAudioCategoryOption.allowBluetoothA2DP,
              AppleAudioCategoryOption.allowAirPlay,
              if (!toEar) AppleAudioCategoryOption.defaultToSpeaker,
            },
            mode: toEar ? AppleAudioMode.voiceChat : AppleAudioMode.videoChat,
          ),
        ),
      );
    } catch (e, stack) {
      AppLog.instance.error('Voice room sound not set up', e, stack);
    }
  }

  Future<void> _onCall(MethodCall call) async {
    final args = call.arguments as Map<Object?, Object?>? ?? const {};
    final event = switch (call.method) {
      'muted' => ChatRoomDeviceMuted(isMuted: args['isMuted'] == true),
      'leave' => const ChatRoomDeviceLeft(),
      'interrupted' => ChatRoomDeviceInterrupted(
        isInterrupted: args['isInterrupted'] == true,
      ),
      'outputs' => ChatRoomDeviceOutputs(
        hasHeadset: args['hasHeadset'] == true,
        hasEarpiece: args['hasEarpiece'] == true,
      ),
      _ => null,
    };
    if (event != null) _onEvent(event);
  }

  static Future<void> _call(String method, [Object? arguments]) async {
    try {
      await channel.invokeMethod<void>(method, arguments);
    } catch (e, stack) {
      AppLog.instance.error('Voice room $method failed', e, stack);
    }
  }
}
