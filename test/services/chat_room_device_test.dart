import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/chat_room_device.dart';
import 'package:quark/services/chat_room_device_phone.dart';

/// What the app and the phone tell each other about a voice room (#5942).
void main() {
  const channel = PhoneChatRoomDevice.channel;
  const phones = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });
  const status = (
    title: '#general',
    isMuted: true,
    canTalk: true,
    isInside: false,
    output: ChatRoomOutput.speaker,
    hasHeadset: false,
  );

  testWidgets('holds the room and lets it go', variant: phones, (tester) async {
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call);
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    final device = ChatRoomDevice((_) {});
    await device.show(status);
    await device.leave(soundClosed: Future.value());
    expect(calls.map((c) => c.method), ['show', 'stop']);
    expect(calls.first.arguments, {
      'title': '#general',
      'isMuted': true,
      'canTalk': true,
      'isInside': false,
    });
  });

  testWidgets('hears what the phone did', variant: phones, (tester) async {
    final events = <ChatRoomDeviceEvent>[];
    ChatRoomDevice(events.add);
    Future<void> send(String method, [Map<String, bool>? arguments]) =>
        tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(MethodCall(method, arguments)),
          (_) {},
        );
    await send('muted', {'isMuted': true});
    await send('leave');
    await send('interrupted', {'isInterrupted': true});
    await send('outputs', {'hasHeadset': true, 'hasEarpiece': false});
    expect(events, [
      isA<ChatRoomDeviceMuted>().having((e) => e.isMuted, 'isMuted', isTrue),
      isA<ChatRoomDeviceLeft>(),
      isA<ChatRoomDeviceInterrupted>().having(
        (e) => e.isInterrupted,
        'isInterrupted',
        isTrue,
      ),
      isA<ChatRoomDeviceOutputs>()
          .having((e) => e.hasHeadset, 'hasHeadset', isTrue)
          .having((e) => e.hasEarpiece, 'hasEarpiece', isFalse),
    ]);
  });

  testWidgets(
    'does nothing on a computer',
    variant: TargetPlatformVariant.desktop(),
    (tester) async => expect(ChatRoomDevice((_) {}), isA<NoChatRoomDevice>()),
  );
}
