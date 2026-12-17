import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/video_chapters_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens a player's chapters in a bottom sheet, the one at [position]
/// highlighted, kept current while [player] notifies; picking one calls
/// [onSeek] with its start and closes the sheet. The inline and full-screen
/// video players and the audio player (over its music engine) all open it.
Future<void> showChapterSheet(
  BuildContext context,
  VideoChaptersController chapters, {
  required Listenable player,
  required ValueGetter<Duration> position,
  required ValueChanged<Duration> onSeek,
}) {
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
              position: position(),
              isLoading: chapters.isLoading,
              error: error == null
                  ? null
                  : Errors.message(error, 'load the chapters'),
              onSelected: (index) {
                onSeek(chapters.chapters[index].start);
                Navigator.pop(sheetContext);
              },
            );
          },
        ),
      ),
    ),
  );
}
