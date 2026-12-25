import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

/// Compact badge on a photo in a shared album that has comments (#4182): a
/// speech-bubble icon and the count, with a dot when some are new to the
/// viewer.
///
/// Colors are fixed rather than themed, matching `GuestUploadBadge` and
/// `SharedLibraryBadge`, because the pill sits over a photograph rather than
/// a surface.
///
/// Emits no `ValueKey`s; the tile hosting it carries its own key.
///
/// ```dart
/// if (photo.commentCount > 0)
///   PhotoCommentBadge(count: photo.commentCount, hasNew: photo.hasNewComments),
/// ```
class PhotoCommentBadge extends StatelessWidget {
  /// Creates the badge.
  const PhotoCommentBadge({
    required this.count,
    this.hasNew = false,
    super.key,
  });

  /// How many comments the photo has.
  final int count;

  /// Whether some of them are new to the viewer.
  final bool hasNew;

  /// The badge in words, for tooltips and semantics: "3 comments, new".
  static String label(int count, {bool hasNew = false}) {
    final comments = count == 1 ? '1 comment' : '$count comments';
    return hasNew ? '$comments, new' : comments;
  }

  @override
  Widget build(BuildContext context) {
    final text = label(count, hasNew: hasNew);
    return Tooltip(
      message: text,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        decoration: BoxDecoration(
          color: Colors.black54,
          borderRadius: BorderRadius.circular(3),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              QuarkIcons.forum_outlined,
              size: 12,
              color: Colors.white,
            ),
            const SizedBox(width: 2),
            Text(
              '$count',
              semanticsLabel: text,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 10,
                fontWeight: FontWeight.w600,
                height: 1.1,
              ),
            ),
            if (hasNew) ...[
              const SizedBox(width: 3),
              Container(
                width: 6,
                height: 6,
                decoration: const BoxDecoration(
                  color: Colors.white,
                  shape: BoxShape.circle,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
