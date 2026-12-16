import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/audio_bookmarks_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The audio player's bookmarks sheet (#4931): [bookmarks]' list, read
/// afresh as it opens. Picking one calls [onSeek] with its position and
/// closes the sheet; deleting one stays.
Future<void> showAudioBookmarksSheet(
  BuildContext context, {
  required AudioBookmarksController bookmarks,
  required ValueChanged<Duration> onSeek,
}) {
  bookmarks.load();
  return showQuarkSheet<void>(
    context,
    title: 'Bookmarks',
    scrollable: false,
    builder: (sheetContext) => ListenableBuilder(
      listenable: bookmarks,
      builder: (_, _) {
        final error = bookmarks.error;
        return MusicBookmarkList(
          key: const ValueKey('audio_player_bookmark_list'),
          bookmarks: bookmarks.bookmarks,
          isLoading: bookmarks.isLoading,
          error: error == null
              ? null
              : Errors.message(
                  error,
                  bookmarks.deleteFailed
                      ? 'delete the bookmark'
                      : 'load the bookmarks',
                ),
          onSelected: (bookmark) {
            onSeek(bookmark.position);
            Navigator.pop(sheetContext);
          },
          onDelete: bookmarks.isDeleting ? null : bookmarks.delete,
        );
      },
    ),
  );
}
