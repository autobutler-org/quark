import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

/// The "LIVE" chip overlaid on a live photo.
///
/// It has two forms, chosen by [ready]. Left null it is the compact chip a
/// thumbnail corner wants: text only, small enough to sit over a grid tile.
/// Given a value it is the larger viewer badge, with a status dot that lights
/// up once the live video can play, because a full-screen viewer has room to
/// say whether the video is still loading. When the video cannot be played
/// the viewer badge stays dim and [error] is written under it, so the photo
/// reads as a still with a reason and never as one still loading.
///
/// The viewer badge has a third, disabled state for a live video that cannot
/// play at all: pass [unavailableMessage] and the dot becomes a warning
/// glyph, the text is struck through, and the message is the badge's tooltip.
///
/// Its colors are deliberately fixed rather than themed: it is drawn on top of
/// a photograph, not on a surface, so a scrim and white text are what keep it
/// readable over whatever the image happens to be. Theme tokens would follow
/// the app into light mode and disappear against a bright picture.
///
/// Emits no `ValueKey`s; the thumbnail or viewer it sits on carries the tap
/// target.
///
/// ```dart
/// Stack(
///   children: [
///     thumbnail,
///     if (photo.hasLiveVideo)
///       const Positioned(top: 4, left: 4, child: LiveBadge()),
///     if (isViewer)
///       Positioned(
///         top: 12,
///         left: 12,
///         child: LiveBadge(
///           ready: videoReady,
///           unavailableMessage: videoFailed ? cannotPlayMessage : null,
///           error: videoError,
///         ),
///       ),
///   ],
/// );
/// ```
class LiveBadge extends StatelessWidget {
  /// Whether the live video has loaded far enough to play.
  ///
  /// Null on a thumbnail, where nothing is loading and the badge only marks
  /// the photo as live; the compact chip is drawn instead of the viewer badge.
  /// False dims the dot and the text while the video loads, true lights them.
  final bool? ready;

  /// Why the live video cannot play, in the caller's words; null when it can
  /// or is still loading.
  ///
  /// Set, it draws the viewer badge disabled whatever [ready] says, and shows
  /// this as its tooltip.
  final String? unavailableMessage;

  /// Why the live video cannot be played, as a sentence the caller wrote, or
  /// null when it can. Drawn under the viewer badge only; a thumbnail has no
  /// room for it.
  final String? error;

  /// Creates the badge. Pass [ready] for the viewer form, [unavailableMessage]
  /// for its disabled state, and [error] for a sentence under the badge.
  const LiveBadge({super.key, this.ready, this.unavailableMessage, this.error});

  @override
  Widget build(BuildContext context) {
    final unavailableMessage = this.unavailableMessage;
    final ready = unavailableMessage == null ? this.ready : false;
    final error = this.error;
    if (ready == null) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        decoration: BoxDecoration(
          color: Colors.black54,
          borderRadius: BorderRadius.circular(3),
        ),
        child: const Text(
          'LIVE',
          style: TextStyle(
            color: Colors.white,
            fontSize: 11,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.3,
          ),
        ),
      );
    }
    final badge = Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.black54,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: Colors.white24),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (unavailableMessage != null)
            const Icon(
              QuarkIcons.error_outline,
              size: 12,
              color: Colors.white54,
            )
          else
            Icon(
              QuarkIcons.circle,
              size: 8,
              color: ready ? Colors.yellowAccent : Colors.white38,
            ),
          const SizedBox(width: 5),
          Text(
            'LIVE',
            style: TextStyle(
              color: ready ? Colors.white : Colors.white54,
              fontSize: 11,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.5,
              decoration: unavailableMessage == null
                  ? null
                  : TextDecoration.lineThrough,
              decorationColor: Colors.white54,
            ),
          ),
        ],
      ),
    );
    Widget shown = badge;
    if (error != null) {
      shown = ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 280),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 6,
          children: [
            badge,
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.black54,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                error,
                style: const TextStyle(color: Colors.white, fontSize: 13),
              ),
            ),
          ],
        ),
      );
    }
    if (unavailableMessage == null) return shown;
    return Tooltip(message: unavailableMessage, child: shown);
  }
}
