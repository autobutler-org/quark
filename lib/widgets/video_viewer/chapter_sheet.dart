import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/video_chapters_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:video_player/video_player.dart';

/// Opens the video player's chapters in a bottom sheet, the one playing
/// highlighted; picking one seeks [player] to its start and closes the
/// sheet. The inline and the full-screen player both open it.
Future<void> showChapterSheet(
  BuildContext context,
  VideoChaptersController chapters,
  VideoPlayerController player,
) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.8,
        ),
        child: ListenableBuilder(
          listenable: Listenable.merge([chapters, player]),
          builder: (_, _) {
            final error = chapters.error;
            return ChapterList(
              key: const ValueKey('video_chapter_list'),
              chapters: chapters.chapters,
              position: player.value.position,
              isLoading: chapters.isLoading,
              error: error == null
                  ? null
                  : Errors.message(error, 'load the chapters'),
              onSelected: (index) {
                player.seekTo(chapters.chapters[index].start);
                Navigator.pop(sheetContext);
              },
            );
          },
        ),
      ),
    ),
  );
}
