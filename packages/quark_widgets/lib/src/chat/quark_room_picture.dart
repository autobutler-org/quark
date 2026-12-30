import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../layout/quark_bar_icon_button.dart';
import '../models/chat_room_picture_item.dart';
import '../theme/quark_tokens.dart';
import 'quark_room_people/room_avatar.dart';

/// One person's camera in a voice room (#5845): their picture with their name
/// on it, and an edge around it while they talk.
///
/// It fills the box it is given. [pictureBuilder] is built the whole time the
/// camera is on, because whoever sends the picture may only do so while it is
/// on the screen. Until [ChatRoomPictureItem.isShowing] it lies hidden under
/// their avatar, so a picture that is late, missing or unreadable is never
/// seen broken.
///
/// [onChooseCamera] puts a button on it, for the person's own picture. Nothing
/// moves but the avatar's ring, which holds still under reduced motion.
///
/// Key prefixes: `room_picture_<id>` on the box, `room_picture_avatar_<id>` on
/// the avatar over a picture that isn't showing, and `room_picture_camera` on
/// the button.
///
/// ```dart
/// QuarkRoomPicture(
///   item: ChatRoomPictureItem(person: ada, isShowing: true),
///   pictureBuilder: (context, id) => cameraOf(id),
/// );
/// ```
class QuarkRoomPicture extends StatelessWidget {
  /// Creates the picture of [item].
  const QuarkRoomPicture({
    required this.item,
    required this.pictureBuilder,
    this.avatarBuilder,
    this.onChooseCamera,
    this.chooseCameraTooltip = 'Choose camera',
    super.key,
  });

  /// Whose picture it is, and whether it can be seen.
  final ChatRoomPictureItem item;

  /// Builds a person's picture from their id, to fill its box.
  final Widget Function(BuildContext context, String id) pictureBuilder;

  /// Builds a person's avatar from their id at a diameter; null draws their
  /// initials.
  final Widget Function(BuildContext context, String id, double size)?
  avatarBuilder;

  /// Called to change to another camera. Null leaves the button out.
  final VoidCallback? onChooseCamera;

  /// What the button does: a phone's switches between front and back.
  final String chooseCameraTooltip;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final person = item.person;
    final onChooseCamera = this.onChooseCamera;
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: [
        '${person.name}, camera on',
        if (!item.isShowing) 'picture not showing',
        if (person.isTalking) 'talking',
      ].join(', '),
      child: ClipRRect(
        key: ValueKey('room_picture_${person.id}'),
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        child: Stack(
          fit: StackFit.expand,
          children: [
            ExcludeSemantics(child: pictureBuilder(context, person.id)),
            if (!item.isShowing)
              ColoredBox(
                key: ValueKey('room_picture_avatar_${person.id}'),
                color: tokens.input,
                child: LayoutBuilder(
                  builder: (context, box) => Center(
                    child: RoomAvatar(
                      person: person,
                      size: (box.biggest.shortestSide / 2).clamp(24, 96),
                      avatarBuilder: avatarBuilder,
                    ),
                  ),
                ),
              ),
            if (person.isTalking)
              DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(tokens.radiusMd),
                  border: Border.all(color: tokens.success, width: 3),
                ),
              ),
            PositionedDirectional(
              start: tokens.spacingXs,
              end: 0,
              bottom: 0,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Align(
                      alignment: AlignmentDirectional.bottomStart,
                      child: Padding(
                        padding: EdgeInsets.only(bottom: tokens.spacingXs),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: tokens.card.withValues(alpha: 0.85),
                            borderRadius: BorderRadius.circular(
                              tokens.radiusSm,
                            ),
                          ),
                          child: Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: tokens.spacingXs,
                            ),
                            child: ExcludeSemantics(
                              child: Text(
                                person.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: tokens.cardForeground,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (onChooseCamera != null)
                    QuarkBarIconButton(
                      key: const ValueKey('room_picture_camera'),
                      icon: QuarkIcons.switch_camera,
                      tooltip: chooseCameraTooltip,
                      onPressed: onChooseCamera,
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
