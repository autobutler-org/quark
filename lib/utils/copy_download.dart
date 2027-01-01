import 'package:flutter_quill/flutter_quill.dart' show Document;
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/copy_format.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/sharing/copy_format_choices.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// How long the message after a download stays, long enough to read it and
/// reach for **Change**.
const _messageDuration = Duration(seconds: 8);

/// Saves the document, spreadsheet or presentation at [path] to this device
/// as a file other apps open (#5875), without asking first.
///
/// The format is the one last picked for that kind of file, or the best one
/// ([CopyFormat.forDownload]). The message afterward names it, with a
/// **Change** that saves again in another and remembers it. A save that fails
/// offers **Change** too: another format may work, as when the Quark is too
/// old to write this one or unreachable while exporting a PDF (#6036). A PDF
/// that could not show every character says so (#5886). Canceling the save
/// dialog says nothing.
///
/// When [document] returns an open in-memory [Document], a PDF is rendered
/// straight from it without running [beforeSaving] or fetching [path] over the
/// network (#6036). Otherwise [beforeSaving] runs ahead of each save, for an
/// editor to store what is on screen; the save stops when it returns false,
/// having said why itself.
///
/// [path] has to name a file [CopyFormat.forDownload] has formats for.
Future<void> downloadCopy(
  BuildContext context, {
  required String path,
  required String? serial,
  Document? Function()? document,
  Future<bool> Function()? beforeSaving,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final navigator = Navigator.of(context);
  final name = path.split('/').last;

  Future<void> save(CopyFormat format) async {
    late final SnackBarAction change;

    Future<void> pickAnother() async {
      if (!navigator.mounted) return;
      final picked = await showQuarkSheet<CopyFormat>(
        navigator.context,
        title: 'Save as',
        builder: (sheetContext) => CopyFormatChoices(
          formats: CopyFormat.forDownload(name),
          current: format,
          onPicked: Navigator.of(sheetContext).pop,
        ),
      );
      if (picked == null) return;
      await AppSettings.instance.setDownloadFormat(name, picked);
      await save(picked);
    }

    change = SnackBarAction(label: 'Change', onPressed: pickAnother);

    String message;
    try {
      final inMemory = format == CopyFormat.pdf ? document?.call() : null;
      if (inMemory == null && !(await beforeSaving?.call() ?? true)) return;
      var showsAll = true;
      final saved = await saveDownloadedCopy(
        path,
        serial: serial,
        fileName: format.nameFor(name),
        format: format,
        document: inMemory,
        onPdfChecked: (all) => showsAll = all,
      );
      if (saved == null) return;
      message = showsAll
          ? format.savedMessage
          : '${format.savedMessage}, but some characters won’t show in it';
    } catch (e) {
      message = Errors.message(e, 'download the file');
    }
    if (!messenger.mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        action: change,
        duration: _messageDuration,
        persist: false,
      ),
    );
  }

  final format = AppSettings.instance.downloadFormatFor(name);
  if (format != null) await save(format);
}

/// What [downloadCopy] saves with. A test, which has no save dialog, swaps it.
@visibleForTesting
Future<SavedDownload?> Function(
  String path, {
  String? serial,
  required String fileName,
  CopyFormat? format,
  Document? document,
  void Function(bool showsAll)? onPdfChecked,
})
saveDownloadedCopy = FilesService.saveCopy;
