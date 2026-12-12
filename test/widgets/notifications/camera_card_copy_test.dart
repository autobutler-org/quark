import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/app_notification.dart';
import 'package:quark/widgets/notifications/notification_copy.dart';

/// #4186: the words for a camera card plugged into the Quark.
void main() {
  test('says what a card holds, in the singular where it is one', () {
    expect(
      cameraCardContents(photos: 214, videos: 6),
      '214 photos and 6 videos',
    );
    expect(cameraCardContents(photos: 1, videos: 0), '1 photo');
    expect(cameraCardContents(photos: 0, videos: 3), '3 videos');
    expect(cameraCardContents(photos: 0, videos: 0), '0 photos');
  });

  test('the notification names the counts and where to import', () {
    const notification = AppNotification(
      type: NotificationType.cameraCard,
      link: '/system/storage',
      deviceSerial: 'CARD01',
      photos: 214,
      videos: 6,
    );
    expect(notification.type.title, 'Camera card connected');
    expect(
      notification.body(const DefaultMaterialLocalizations()),
      'It holds 214 photos and 6 videos. Open Storage to import them.',
    );
  });
}
