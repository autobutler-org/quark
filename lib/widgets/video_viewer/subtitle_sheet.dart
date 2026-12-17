import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/subtitle_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens the video player's subtitle choices in a bottom sheet: Off and each
/// subtitle track beside or inside the video, and the text's size, color and
/// background. Each pick applies at once and is saved to the account; a
/// failure shows in a snack bar. The inline and the full-screen player both
/// open it.
Future<void> showSubtitleSheet(
  BuildContext context,
  SubtitleController subtitles,
) {
  Future<void> attempt(Future<void> Function() action, String what) async {
    try {
      await action();
    } catch (e) {
      if (context.mounted) showMessage(context, Errors.message(e, what));
    }
  }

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
          listenable: subtitles,
          builder: (_, _) {
            final listError = subtitles.listError;
            return SubtitleSettingsPanel(
              key: const ValueKey('video_subtitle_panel'),
              tracks: [for (final t in subtitles.tracks) t.toOption()],
              selectedId: subtitles.selected?.id,
              appearance: subtitles.appearance,
              isLoading: subtitles.isLoading,
              error: listError == null
                  ? null
                  : Errors.message(listError, 'list the subtitles'),
              onTrackSelected: (id) => attempt(
                () => subtitles.select(id),
                id == null ? 'turn the subtitles off' : 'show the subtitles',
              ),
              onAppearanceChanged: (appearance) => attempt(
                () => subtitles.setAppearance(appearance),
                'save your subtitle settings',
              ),
            );
          },
        ),
      ),
    ),
  );
}
