import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/chat_room_camera_livekit.dart';
import 'package:quark/services/chat_room_media.dart';

/// Why a camera in a voice room gives no picture (#5845), from what each
/// platform says.
void main() {
  for (final (says, hasCamera, problem) in [
    (
      'PlatformException(getUserMedia, DOMException, NotAllowedError, null)',
      true,
      ChatRoomCameraProblem.denied,
    ),
    (
      'Unable to getUserMedia: NotFoundError',
      false,
      ChatRoomCameraProblem.missing,
    ),
    (
      'Unable to getUserMedia: NotFoundError: Requested device not found',
      true,
      ChatRoomCameraProblem.missing,
    ),
    // Windows and Linux only leave the picture out.
    ('Failed to create stream', false, ChatRoomCameraProblem.missing),
    ('Failed to create stream', true, ChatRoomCameraProblem.busy),
    (
      'Unable to getUserMedia: NotReadableError: Could not start video source',
      true,
      ChatRoomCameraProblem.busy,
    ),
  ]) {
    test('"$says"${hasCamera ? '' : ' without a camera'} is $problem', () {
      expect(
        LiveKitRoomCamera.problemOf(Exception(says), hasCamera: hasCamera),
        problem,
      );
    });
  }
}
