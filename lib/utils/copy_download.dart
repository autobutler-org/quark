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
/// A CSV holds one tab of a spreadsheet (#6095). [openTab] returns the tab
/// the editor shows when the save starts, and the message names it when the
/// workbook has more than one. Without [openTab], as from Files, the CSV holds
/// the first tab.
///
/// [path] has to name a file [CopyFormat.forDownload] has formats for.
Future<void> downloadCopy(
  BuildContext context, {
  required String path,
  required String? serial,
  Document? Function()? document,
  Future<bool> Function()? beforeSaving,
  OpenTab Function()? openTab,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final navigator = Navigator.of(context);
  final name = path.split('/').last;

  Future<void> save(CopyFormat format) async {
    Future<void> pickAnother() async {
      if (!navigator.mounted) return;
      final picked = await pickDownloadFormat(navigator.context, path);
      if (picked != null) await save(picked);
    }

    final change = SnackBarAction(label: 'Change', onPressed: pickAnother);

    String message;
    try {
      final inMemory = format == CopyFormat.pdf ? document?.call() : null;
      if (inMemory == null && !(await beforeSaving?.call() ?? true)) return;
      final tab = format == CopyFormat.csv ? openTab?.call() : null;
      var showsAll = true;
      final saved = await saveDownloadedCopy(
        path,
        serial: serial,
        fileName: format.nameFor(name),
        format: format,
        document: inMemory,
        tab: tab?.index,
        onPdfChecked: (all) => showsAll = all,
      );
      if (saved == null) return;
      message = switch (tab) {
        (:final name, :final count, index: _) when count > 1 =>
          'Saved the $name tab as ${format.label}',
        _ when !showsAll =>
          '${format.savedMessage}, but some characters won’t show in it',
        _ => format.savedMessage,
      };
    } catch (e) {
      message = Errors.saveCopy(
        e,
        format: format.label,
        newFormat: format.needsRecentQuark,
      );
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

/// Lists every format the file at [path] downloads as, the remembered one
/// checked, and remembers the one tapped for that kind of file on this device
/// (#5875). Null when the list is closed, or the file downloads as it is.
///
/// **Change** uses it, and **Other formats…** runs it ahead of [downloadCopy]
/// (#6095), before an editor shows itself busy saving.
Future<CopyFormat?> pickDownloadFormat(
  BuildContext context,
  String path,
) async {
  final current = AppSettings.instance.downloadFormatFor(path);
  if (current == null) return null;
  final picked = await showQuarkSheet<CopyFormat>(
    context,
    title: 'Save as',
    builder: (sheetContext) => CopyFormatChoices(
      formats: CopyFormat.forDownload(path),
      current: current,
      onPicked: Navigator.of(sheetContext).pop,
    ),
  );
  if (picked != null) {
    await AppSettings.instance.setDownloadFormat(path, picked);
  }
  return picked;
}

/// **Other formats…** (#6095): [pickDownloadFormat], then [downloadCopy] in
/// the format picked. Closing the list saves nothing.
Future<void> downloadCopyInOtherFormat(
  BuildContext context, {
  required String path,
  required String? serial,
}) async {
  if (await pickDownloadFormat(context, path) == null) return;
  if (!context.mounted) return;
  await downloadCopy(context, path: path, serial: serial);
}

/// What a Download row for the file [name] says (#6095): the format it saves
/// in, such as "Download as Word", or plain "Download" for a file that
/// downloads as it is.
String downloadLabelFor(String name) {
  final format = AppSettings.instance.downloadFormatFor(name);
  return format == null ? 'Download' : 'Download as ${format.label}';
}

/// What the row under Download says, which opens every format (#6095).
const otherFormatsLabel = 'Other formats…';

/// The tab a spreadsheet editor shows: its position, its name, and how many
/// tabs the workbook has.
typedef OpenTab = ({int index, String name, int count});

/// What [downloadCopy] saves with. A test, which has no save dialog, swaps it.
@visibleForTesting
Future<SavedDownload?> Function(
  String path, {
  String? serial,
  required String fileName,
  CopyFormat? format,
  Document? document,
  int? tab,
  void Function(bool showsAll)? onPdfChecked,
})
saveDownloadedCopy = FilesService.saveCopy;
