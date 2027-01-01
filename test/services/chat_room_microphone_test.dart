// cspell:words audioinput
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:quark/services/chat_room_device_phone.dart';
import 'package:quark/services/chat_room_media.dart';
import 'package:quark/services/chat_room_media_livekit.dart';
import 'package:quark/services/chat_room_platform_io.dart';
import 'package:quark/utils/voice_rooms.dart';

class _Track extends Fake implements MediaStreamTrack {
  @override
  bool enabled = true;
}

/// A sender that notes whether what it was given was silent, and runs
/// [meanwhile] before it has moved.
class _Sender extends Fake implements RTCRtpSender {
  _Sender({this.meanwhile, this.fails = false});

  final void Function()? meanwhile;
  final bool fails;
  bool? wasSilent;

  @override
  Future<void> replaceTrack(MediaStreamTrack? track) async {
    wasSilent = !track!.enabled;
    await Future<void>.delayed(Duration.zero);
    meanwhile?.call();
    if (fails) throw StateError('refused');
    wasSilent = wasSilent! && !track.enabled;
  }
}

/// Switching the microphone in a voice room (#5986).
void main() {
  group('a new microphone', () {
    for (final muted in [true, false]) {
      test('is silent until it is sent, then as '
          '${muted ? 'muted' : 'open'} as the one before', () async {
        final from = _Track()..enabled = !muted;
        final to = _Track();
        final sender = _Sender();
        var moved = 0;
        await LiveKitRoomMedia.moveMicrophone(
          sender,
          from: from,
          to: to,
          onMoved: () {
            moved++;
            expect(to.enabled, isFalse);
          },
        );
        expect(sender.wasSilent, isTrue);
        expect(moved, 1);
        expect(to.enabled, !muted);
      });
    }

    test('stays silent when muted during the switch', () async {
      final from = _Track();
      final to = _Track();
      await LiveKitRoomMedia.moveMicrophone(
        _Sender(meanwhile: () => from.enabled = false),
        from: from,
        to: to,
        onMoved: () {},
      );
      expect(to.enabled, isFalse);
    });

    test('that is refused is never turned on', () async {
      final from = _Track();
      final to = _Track();
      await expectLater(
        LiveKitRoomMedia.moveMicrophone(
          _Sender(fails: true),
          from: from,
          to: to,
          onMoved: () => fail('it did not move'),
        ),
        throwsStateError,
      );
      expect(to.enabled, isFalse);
      expect(from.enabled, isTrue);
    });
  });

  test('a microphone works once more was recorded, and not before', () async {
    List<StatsReport> recorded(Object? seconds) => [
      StatsReport('a', 'outbound-rtp', 0, {'totalSamplesDuration': 99}),
      StatsReport('b', 'media-source', 0, {'totalSamplesDuration': ?seconds}),
    ];
    var reads = 0;
    expect(
      await LiveKitRoomMedia.isRecording(() async => recorded('${reads++}')),
      isTrue,
    );
    reads = 0;
    expect(
      await LiveKitRoomMedia.isRecording(
        () async => recorded(reads++ == 0 ? 0 : 1),
        within: const Duration(seconds: 1),
      ),
      isFalse,
      reason: 'it has to go on',
    );
    final waited = Stopwatch()..start();
    expect(
      await LiveKitRoomMedia.isRecording(() async => recorded(4)),
      isFalse,
    );
    expect(
      waited.elapsed,
      greaterThanOrEqualTo(VoiceRoomConfig.microphoneStartsWithin),
    );
  });

  test('only Windows has to be asked for its default', () {
    final id = windowsDefaultMicrophone();
    // CI's Windows machines have no microphone, so there the answer is that
    // there is none.
    if (id == null) return;
    expect(Platform.isWindows, isTrue);
    expect(id, startsWith('{0.0.1.'));
  });

  test(
    'every desktop app, Linux included, lists its microphones (#6038)',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const webrtc = MethodChannel('FlutterWebRTC.Method');
      const webrtcEvents = MethodChannel('FlutterWebRTC.Event');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(webrtcEvents, (_) async => null);
      messenger.setMockMethodCallHandler(webrtc, (call) async {
        if (call.method == 'getSources') {
          return {
            'sources': [
              {'deviceId': 'default', 'label': 'Default', 'kind': 'audioinput'},
              {
                'deviceId': 'alsa_input.usb-headset',
                'label': 'USB Headset',
                'kind': 'audioinput',
              },
              {
                'deviceId': 'alsa_input.pci-internal',
                'label': '',
                'kind': 'audioinput',
              },
            ],
          };
        }
        return null;
      });
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        messenger.setMockMethodCallHandler(webrtc, null);
        messenger.setMockMethodCallHandler(webrtcEvents, null);
      });

      const expected = [
        ChatRoomMicrophone(id: 'alsa_input.usb-headset', name: 'USB Headset'),
        ChatRoomMicrophone(id: 'alsa_input.pci-internal', name: 'Microphone 2'),
      ];
      for (final platform in const [
        TargetPlatform.linux,
        TargetPlatform.macOS,
        TargetPlatform.windows,
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        expect(
          await LiveKitRoomMedia((_) {}).microphones(),
          expected,
          reason: '$platform',
        );
      }
    },
  );

  test(
    'phones list one built-in microphone and any wired or Bluetooth headset (#5988)',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const webrtc = MethodChannel('FlutterWebRTC.Method');
      const webrtcEvents = MethodChannel('FlutterWebRTC.Event');
      const voiceRoom = PhoneChatRoomDevice.channel;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(webrtcEvents, (_) async => null);
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        messenger.setMockMethodCallHandler(webrtc, null);
        messenger.setMockMethodCallHandler(webrtcEvents, null);
        messenger.setMockMethodCallHandler(voiceRoom, null);
      });

      // Native phone channel path (iOS and Android).
      messenger.setMockMethodCallHandler(voiceRoom, (call) async {
        if (call.method == 'audioInputs') {
          return [
            {
              'id': 'microphone-bottom',
              'name': 'Built-in microphone',
              'isBluetooth': false,
            },
            {'id': 'wired-headset', 'name': 'Wired headset'},
            {'id': 'bluetooth', 'name': 'Pixel Buds', 'isBluetooth': true},
          ];
        }
        return null;
      });
      for (final phone in const [TargetPlatform.android, TargetPlatform.iOS]) {
        debugDefaultTargetPlatformOverride = phone;
        expect(await LiveKitRoomMedia((_) {}).microphones(), const [
          ChatRoomMicrophone(
            id: 'microphone-bottom',
            name: 'Built-in microphone',
          ),
          ChatRoomMicrophone(id: 'wired-headset', name: 'Wired headset'),
          ChatRoomMicrophone(
            id: 'bluetooth',
            name: 'Pixel Buds',
            isBluetooth: true,
          ),
        ], reason: '$phone channel');
      }

      // Fallback to WebRTC enumeration when the phone channel is absent:
      // Android collapses its secondary built-in microphones, and both systems
      // mark Bluetooth inputs.
      messenger.setMockMethodCallHandler(voiceRoom, null);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      messenger.setMockMethodCallHandler(webrtc, (call) async {
        if (call.method == 'getSources') {
          return {
            'sources': [
              {
                'deviceId': 'microphone-back',
                'label': 'Built-in Microphone (back)',
                'groupId': 'microphone',
                'kind': 'audioinput',
              },
              {
                'deviceId': 'microphone-bottom',
                'label': 'Built-in Microphone (bottom)',
                'groupId': 'microphone',
                'kind': 'audioinput',
              },
              {
                'deviceId': 'wired-headset',
                'label': 'Wired Headset Microphone',
                'groupId': 'wired-headset',
                'kind': 'audioinput',
              },
              {
                'deviceId': 'bluetooth',
                'label': 'Pixel Buds',
                'groupId': 'bluetooth',
                'kind': 'audioinput',
              },
            ],
          };
        }
        return null;
      });
      expect(await LiveKitRoomMedia((_) {}).microphones(), const [
        ChatRoomMicrophone(
          id: 'microphone-bottom',
          name: 'Built-in microphone',
        ),
        ChatRoomMicrophone(
          id: 'wired-headset',
          name: 'Wired Headset Microphone',
        ),
        ChatRoomMicrophone(
          id: 'bluetooth',
          name: 'Pixel Buds',
          isBluetooth: true,
        ),
      ]);

      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      messenger.setMockMethodCallHandler(webrtc, (call) async {
        if (call.method == 'getSources') {
          return {
            'sources': [
              {
                'deviceId': 'Built-In Microphone',
                'label': 'iPhone Microphone',
                'groupId': 'MicrophoneBuiltIn',
                'kind': 'audioinput',
              },
              {
                'deviceId': 'AA:BB-headset',
                'label': 'AirPods',
                'groupId': 'BluetoothHFP',
                'kind': 'audioinput',
              },
            ],
          };
        }
        return null;
      });
      expect(await LiveKitRoomMedia((_) {}).microphones(), const [
        ChatRoomMicrophone(
          id: 'Built-In Microphone',
          name: 'iPhone Microphone',
        ),
        ChatRoomMicrophone(
          id: 'AA:BB-headset',
          name: 'AirPods',
          isBluetooth: true,
        ),
      ]);
    },
  );

  test(
    'selecting a phone microphone reaches the phone channel or WebRTC (#5988)',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const webrtc = MethodChannel('FlutterWebRTC.Method');
      const voiceRoom = PhoneChatRoomDevice.channel;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final phoneCalls = <String?>[];
      final webrtcCalls = <String?>[];
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        messenger.setMockMethodCallHandler(webrtc, null);
        messenger.setMockMethodCallHandler(voiceRoom, null);
      });

      messenger.setMockMethodCallHandler(webrtc, (call) async {
        if (call.method == 'selectAudioInput') {
          webrtcCalls.add(
            (call.arguments as Map<Object?, Object?>)['deviceId'] as String?,
          );
        }
        return null;
      });
      messenger.setMockMethodCallHandler(voiceRoom, (call) async {
        if (call.method == 'selectAudioInput') {
          phoneCalls.add(
            (call.arguments as Map<Object?, Object?>)['deviceId'] as String?,
          );
        }
        return null;
      });

      for (final phone in const [TargetPlatform.android, TargetPlatform.iOS]) {
        debugDefaultTargetPlatformOverride = phone;
        await LiveKitRoomMedia.selectAudioInput('bluetooth');
        await LiveKitRoomMedia.selectAudioInput(null);
      }
      expect(phoneCalls, ['bluetooth', null, 'bluetooth', null]);
      expect(webrtcCalls, isEmpty);

      // Without the phone channel (e.g. a WebRTC-only harness), Helper reaches
      // FlutterWebRTC.Method.
      messenger.setMockMethodCallHandler(voiceRoom, null);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      await LiveKitRoomMedia.selectAudioInput('wired-headset');
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      await LiveKitRoomMedia.selectAudioInput('usb-mic');
      expect(webrtcCalls, ['wired-headset', 'usb-mic']);
    },
  );
}
