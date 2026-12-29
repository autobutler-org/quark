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
/// old to write this one. A PDF that could not show every character says so
/// (#5886). Canceling the save dialog says nothing.
///
/// [beforeSaving] runs ahead of each save, for an editor to store what is on
/// screen; the save stops when it returns false, having said why itself.
///
/// [path] has to name a file [CopyFormat.forDownload] has formats for.
Future<void> downloadCopy(
  BuildContext context, {
  required String path,
  required String? serial,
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
      if (!(await beforeSaving?.call() ?? true)) return;
      final showsAll =
          format != CopyFormat.pdf || await _pdfShowsAll(path, serial);
      final saved = await saveDownloadedCopy(
        path,
        serial: serial,
        fileName: format.nameFor(name),
        format: format,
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

/// Whether a PDF of the document at [path] shows all of it. True when that
/// could not be checked: the save says what is wrong.
Future<bool> _pdfShowsAll(String path, String? serial) async {
  try {
    return await downloadedPdfShowsAll(path, serial: serial);
  } catch (_) {
    return true;
  }
}

/// What [downloadCopy] checks a document with before saving it as a PDF. A
/// test swaps it.
@visibleForTesting
Future<bool> Function(String path, {String? serial}) downloadedPdfShowsAll =
    FilesService.pdfShowsAll;

/// What [downloadCopy] saves with. A test, which has no save dialog, swaps it.
@visibleForTesting
Future<SavedDownload?> Function(
  String path, {
  String? serial,
  required String fileName,
  CopyFormat? format,
})
saveDownloadedCopy = FilesService.saveCopy;
