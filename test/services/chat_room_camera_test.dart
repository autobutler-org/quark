import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart';
import 'package:quark/services/chat_room_camera_livekit.dart';
import 'package:quark/services/chat_room_cryptors.dart';
import 'package:quark/services/chat_room_media.dart';

class _FakeRoom extends Fake implements Room {}

class _FakeCryptors extends Fake implements ChatRoomCryptors {}

/// Why a camera in a voice room gives no picture (#5845, #6038), from what
/// each platform says.
void main() {
  for (final (error, hasCamera, problem) in <(Object, bool, ChatRoomCameraProblem)>[
    (
      Exception(
        'PlatformException(getUserMedia, DOMException, NotAllowedError, null)',
      ),
      true,
      ChatRoomCameraProblem.denied,
    ),
    (
      PlatformException(
        code: 'PERMISSION_DENIED',
        message: 'Camera permission denied',
      ),
      true,
      ChatRoomCameraProblem.denied,
    ),
    (
      PlatformException(
        code: 'deviceAccessDenied',
        message: 'Camera access is denied',
      ),
      true,
      ChatRoomCameraProblem.denied,
    ),
    (
      'Unable to getUserMedia: java.lang.SecurityException: Lacking privileges to access camera service',
      true,
      ChatRoomCameraProblem.denied,
    ),
    (
      'Unable to getUserMedia: The application is not authorized to use video capture devices.',
      true,
      ChatRoomCameraProblem.denied,
    ),
    (
      Exception('Unable to getUserMedia: NotFoundError'),
      false,
      ChatRoomCameraProblem.missing,
    ),
    (
      Exception(
        'Unable to getUserMedia: NotFoundError: Requested device not found',
      ),
      true,
      ChatRoomCameraProblem.missing,
    ),
    // Windows and Linux only leave the picture out.
    (
      Exception('Failed to create stream'),
      false,
      ChatRoomCameraProblem.missing,
    ),
    (Exception('Failed to create stream'), true, ChatRoomCameraProblem.busy),
    (
      Exception(
        'Unable to getUserMedia: NotReadableError: Could not start video source',
      ),
      true,
      ChatRoomCameraProblem.busy,
    ),
  ]) {
    test('"$error"${hasCamera ? '' : ' without a camera'} is $problem', () {
      expect(LiveKitRoomCamera.problemOf(error, hasCamera: hasCamera), problem);
    });
  }

  test(
    'asks for camera permission on iOS, Android and macOS (#6038)',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const channel = MethodChannel('org.autobutler.quark/voice_room');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var allowed = false;
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'requestCameraPermission') {
          calls++;
          return allowed;
        }
        return null;
      });
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        messenger.setMockMethodCallHandler(channel, null);
      });

      for (final platform in const [
        TargetPlatform.android,
        TargetPlatform.iOS,
        TargetPlatform.macOS,
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        allowed = false;
        expect(
          await LiveKitRoomCamera.mayUseCamera(),
          isFalse,
          reason: '$platform',
        );
        allowed = true;
        expect(
          await LiveKitRoomCamera.mayUseCamera(),
          isTrue,
          reason: '$platform',
        );
      }
      expect(calls, 6);

      for (final platform in const [
        TargetPlatform.linux,
        TargetPlatform.windows,
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        allowed = false;
        expect(
          await LiveKitRoomCamera.mayUseCamera(),
          isTrue,
          reason: '$platform',
        );
      }
      expect(calls, 6);
    },
  );

  test(
    'open classifies explicit camera permission denial as denied before capture (#6038)',
    () async {
      var queriedDevices = false;
      var createdStream = false;
      final camera = LiveKitRoomCamera(
        _FakeRoom(),
        _FakeCryptors(),
        () {},
        mayUse: () async => false,
        videoInputs: () async {
          queriedDevices = true;
          return const [];
        },
        createStream: (_) async {
          createdStream = true;
          throw StateError('should not capture');
        },
      );

      await expectLater(
        camera.open(null),
        throwsA(
          isA<ChatRoomCameraFailed>().having(
            (e) => e.problem,
            'problem',
            ChatRoomCameraProblem.denied,
          ),
        ),
      );
      expect(queriedDevices, isFalse);
      expect(createdStream, isFalse);
    },
  );
}
