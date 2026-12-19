import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/book_reader_controller.dart'
    show ListBookExportFilesFn;
import 'package:quark/controllers/reading_annotations_mixin.dart';
import 'package:quark/models/reading_annotation.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/widgets/chat/show_chat_save_folder.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Asks for a note on [excerpt] in a [QuarkBookNoteDialog] tinted
/// [highlightColor], starting from [initialNote]; null when canceled
/// (#4870, #4906). The EPUB and PDF readers share it.
Future<String?> showBookNoteDialog(
  BuildContext context, {
  required String excerpt,
  required BookHighlightColor highlightColor,
  String initialNote = '',
}) => showDialog<String>(
  context: context,
  builder: (dialogContext) => QuarkBookNoteDialog(
    excerpt: excerpt,
    initialNote: initialNote,
    highlightColor: highlightColor,
    maxLength: ReadingAnnotation.maxNoteChars,
    onSave: (value) => Navigator.of(dialogContext).pop(value),
    onCancel: () => Navigator.of(dialogContext).pop(),
  ),
);

/// Saves [marks]' notebook as Markdown into a Files folder the reader picks
/// through [listFiles], then says where it landed (#4871, #4906).
Future<void> saveBookNotebookToFiles(
  BuildContext context,
  ReadingAnnotationsMixin marks, {
  required ListBookExportFilesFn listFiles,
}) async {
  if (marks.isExportingNotes || !AppSettings.instance.hasApp(AppId.files)) {
    return;
  }
  final folder = await showChatSaveFolderPicker(
    context,
    title: 'Save notes to Files',
    listFiles: listFiles,
  );
  if (folder == null || !context.mounted) return;
  try {
    final fileName = await marks.exportNotesToFolder(folder);
    if (context.mounted) showMessage(context, 'Saved as $fileName');
  } catch (e) {
    if (context.mounted) {
      showMessage(context, Errors.message(e, 'save your notes'));
    }
  }
}
