import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/music_bookmark_item.dart';
import '../photos/video_badge.dart';
import '../theme/quark_tokens.dart';
import 'music_bookmark_list/music_bookmark_tile.dart';

/// The bookmarks of a long audio file, such as an audiobook, to jump back
/// to: each one's time and note, in the order they come in the file.
///
/// It decides nothing itself: tapping a bookmark calls [onSelected] and its
/// delete button [onDelete], and the caller seeks or deletes. It shows a
/// loader while [isLoading], [error] when the bookmarks could not be read or
/// changed, and a sentence when there are none. Put it in a sheet or a
/// dialog, which titles it; it scrolls when it does not fit.
///
/// Key prefixes: `music_bookmark_<id>` on each bookmark,
/// `music_bookmark_delete_<id>` on its delete button, and
/// `music_bookmark_list_loading`, `music_bookmark_list_error` and
/// `music_bookmark_list_empty` on those states.
///
/// ```dart
/// MusicBookmarkList(
///   bookmarks: controller.bookmarks,
///   isLoading: controller.isLoading,
///   onSelected: (bookmark) => player.seekTo(bookmark.position),
///   onDelete: controller.delete,
/// );
/// ```
class MusicBookmarkList extends StatelessWidget {
  /// Creates the list of [bookmarks].
  const MusicBookmarkList({
    required this.bookmarks,
    required this.onSelected,
    required this.onDelete,
    this.isLoading = false,
    this.error,
    super.key,
  });

  /// The file's bookmarks, in position order.
  final List<MusicBookmarkItem> bookmarks;

  /// Called with the bookmark tapped.
  final ValueChanged<MusicBookmarkItem> onSelected;

  /// Called with the bookmark whose delete button was pressed. Null hides
  /// nothing but disables the buttons, as while a delete is out.
  final ValueChanged<MusicBookmarkItem>? onDelete;

  /// Whether the bookmarks are still being read.
  final bool isLoading;

  /// Why the bookmarks could not be read or changed, written by the caller.
  /// Null when nothing went wrong. Shown above the bookmarks it leaves.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final onDelete = this.onDelete;
    return SingleChildScrollView(
      padding: EdgeInsets.all(tokens.spacingMd),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (error != null)
            Padding(
              padding: EdgeInsets.all(tokens.spacingSm),
              child: Text(
                error,
                key: const ValueKey('music_bookmark_list_error'),
                style: TextStyle(color: tokens.error),
              ),
            ),
          if (isLoading)
            Padding(
              key: const ValueKey('music_bookmark_list_loading'),
              padding: EdgeInsets.all(tokens.spacingSm),
              child: const Center(child: QuarkLoader(size: 20)),
            )
          else if (bookmarks.isEmpty && error == null)
            Padding(
              padding: EdgeInsets.all(tokens.spacingSm),
              child: Text(
                'No bookmarks yet. Add one to come back to this spot.',
                key: const ValueKey('music_bookmark_list_empty'),
                style: TextStyle(color: tokens.mutedForeground),
              ),
            )
          else
            for (final bookmark in bookmarks)
              MusicBookmarkTile(
                key: ValueKey('music_bookmark_${bookmark.id}'),
                deleteKey: ValueKey('music_bookmark_delete_${bookmark.id}'),
                time: VideoBadge.format(bookmark.position),
                note: bookmark.note,
                onTap: () => onSelected(bookmark),
                onDelete: onDelete == null ? null : () => onDelete(bookmark),
              ),
        ],
      ),
    );
  }
}
