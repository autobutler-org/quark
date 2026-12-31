import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/chat_room_picture_item.dart';
import '../theme/quark_tokens.dart';
import 'quark_room_picture.dart';

/// Everyone in a voice room whose camera is on (#5845), above [child], which
/// is the channel's messages.
///
/// The pictures are 16:9 and as large as fit side by side in half the height
/// there is, so [child] always keeps the other half. With no [pictures],
/// [child] has all of it, and it keeps its state as they come and go.
///
/// Key prefixes: `room_pictures` on the pictures, and [QuarkRoomPicture]'s.
///
/// ```dart
/// QuarkRoomPictures(
///   pictures: controller.pictures,
///   pictureBuilder: (context, id) => controller.pictureOf(id),
///   child: messages,
/// );
/// ```
class QuarkRoomPictures extends StatelessWidget {
  /// Creates [pictures] above [child].
  const QuarkRoomPictures({
    required this.pictures,
    required this.pictureBuilder,
    required this.child,
    this.avatarBuilder,
    this.onChooseCamera,
    this.chooseCameraTooltip = 'Choose camera',
    super.key,
  });

  /// Everyone whose camera is on, in the order to show them.
  final List<ChatRoomPictureItem> pictures;

  /// Builds a person's picture from their id, to fill its box.
  final Widget Function(BuildContext context, String id) pictureBuilder;

  /// What the pictures are above.
  final Widget child;

  /// Builds a person's avatar from their id at a diameter; null draws their
  /// initials.
  final Widget Function(BuildContext context, String id, double size)?
  avatarBuilder;

  /// Called to change to another camera, from the button on the person's own
  /// picture. Null leaves it out.
  final VoidCallback? onChooseCamera;

  /// What that button does.
  final String chooseCameraTooltip;

  /// The most of the height the pictures take.
  static const double heightShare = 0.5;

  static const double _aspectRatio = 16 / 9;

  /// How [count] pictures, [gap] apart, are the largest in [room]: how many
  /// side by side, and how wide each is.
  static ({int columns, double width}) fit(int count, Size room, double gap) {
    var best = (columns: 1, width: 0.0);
    for (var columns = 1; columns <= count; columns++) {
      final rows = (count / columns).ceil();
      final width = math.min(
        (room.width - gap * (columns - 1)) / columns,
        (room.height - gap * (rows - 1)) / rows * _aspectRatio,
      );
      if (width > best.width) best = (columns: columns, width: width);
    }
    return best;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final gap = tokens.spacingSm;
    return LayoutBuilder(
      builder: (context, box) {
        final (:columns, :width) = fit(
          pictures.length,
          Size(box.maxWidth - gap * 2, box.maxHeight * heightShare - gap * 2),
          gap,
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (width > 0)
              Padding(
                key: const ValueKey('room_pictures'),
                padding: EdgeInsets.all(gap),
                child: Center(
                  heightFactor: 1,
                  child: SizedBox(
                    // Rounding must not push the last one to another line.
                    width: columns * width + gap * (columns - 1) + 0.01,
                    child: Wrap(
                      alignment: WrapAlignment.center,
                      spacing: gap,
                      runSpacing: gap,
                      children: [
                        for (final item in pictures)
                          SizedBox(
                            key: ValueKey(item.person.id),
                            width: width,
                            height: width / _aspectRatio,
                            child: QuarkRoomPicture(
                              item: item,
                              pictureBuilder: pictureBuilder,
                              avatarBuilder: avatarBuilder,
                              onChooseCamera: item.isOwn
                                  ? onChooseCamera
                                  : null,
                              chooseCameraTooltip: chooseCameraTooltip,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            Expanded(child: child),
          ],
        );
      },
    );
  }
}
