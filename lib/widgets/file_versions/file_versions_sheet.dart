import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/file_versions_controller.dart';
import 'package:quark/models/file_version.dart';
import 'package:quark/pages/file_version_compare_page.dart';
import 'package:quark/pages/file_version_preview_page.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/pages/pdf_viewer_page.dart';
import 'package:quark/pages/svg_viewer_page.dart';
import 'package:quark/pages/video_viewer_page.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/previews_service.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/utils/line_diff.dart';
import 'package:quark/utils/presentation_viewer_files.dart';
import 'package:quark/utils/quark_document_text.dart';
import 'package:quark/widgets/file_browser/archive_text_preview.dart';
import 'package:quark/widgets/file_versions/version_compare_image.dart';
import 'package:quark/widgets/file_versions/version_document_view.dart';
import 'package:quark/widgets/file_versions/version_qdoc_view.dart';
import 'package:quark/widgets/file_versions/version_qsheet_view.dart';
import 'package:quark/widgets/file_versions/version_qslide_view.dart';
import 'package:quark/widgets/pdf_viewer/pdf_bytes_view.dart';
import 'package:quark_slides/quark_slides.dart' show QslideCodec;
import 'package:quark_widgets/quark_widgets.dart';

/// Opens the version history of the file at [relPath] on the internal drive,
/// titled with its [name] (#2992). [size] is the file's size now, which
/// bounds what a comparison downloads. [onRestored] runs once a restore has
/// landed, for a caller holding the file open, such as the slide editor
/// (#4714).
Future<void> showFileVersionsSheet(
  BuildContext context, {
  required String relPath,
  required String name,
  required int size,
  VoidCallback? onRestored,
}) => showQuarkSheet<void>(
  context,
  title: 'Version history · $name',
  builder: (_) => FileVersionsSheet(
    relPath: relPath,
    name: name,
    size: size,
    onRestored: onRestored,
  ),
);

/// The body of the version history sheet: a [FileVersionsPanel] around a
/// [FileVersionsController] that lives as long as the sheet is open.
///
/// Restore and Delete ask first with a [ConfirmDeleteDialog], and "Name
/// current version" asks for the name; each then reloads the list. What any
/// of them comes to is said in the sheet, where a snack bar would be hidden
/// under it.
///
/// Preview opens a version's bytes in a read-only viewer with no path behind
/// it, so nothing it offers can save over the live file: images Flutter
/// decodes itself, SVG, PDF, text, code and CSV as plain text, and the
/// Quark's own documents, spreadsheets and slides drawn as their editors
/// draw them (#4715). A video streams from [FileVersionsController.contentUrl]
/// into a read-only [VideoViewerPage], so it has no size limit (#4737). An
/// office document ([isReadByQuark]) is read by the Quark from the version
/// and drawn read-only, pictures and all (#4738); an Excel workbook in the
/// spreadsheet grid (#4745). Any other kind, and any
/// other version over [maxPreviewBytes] the app would have to hold, says a
/// preview is not available.
///
/// Compare opens a [FileVersionComparePage] on a version and the file as
/// it is now, or on any two saved versions picked in compare-two mode (#3155):
/// a line diff for text, code and CSV, for the text of a Quark document
/// ([quarkDocumentText]) and of an office document the Quark read; the two
/// side by side for images, SVG and PDF. It downloads both, so either over
/// [maxCompareBytes] says the comparison is not available, unless the Quark
/// reads them.
///
/// Files and the slide editor open this same sheet (#4714), so a version, its
/// name, the restore confirmation and the "Before restore" backup are one
/// thing wherever the history is read. [onRestored] tells a caller that holds
/// the file open that it changed underneath it.
class FileVersionsSheet extends StatefulWidget {
  const FileVersionsSheet({
    required this.relPath,
    required this.name,
    required this.size,
    this.controller,
    this.onRestored,
    super.key,
  });

  /// The largest version a preview downloads: it is held in memory whole.
  static const int maxPreviewBytes = 25 * 1024 * 1024;

  /// The largest version or file a comparison downloads. Both sides are held
  /// in memory, and a text diff walks both, so this is lower than
  /// [maxPreviewBytes].
  static const int maxCompareBytes = 5 * 1024 * 1024;

  /// What the sheet says for a file it has no comparison for.
  static const String compareUnavailable =
      "Comparing isn't available for this kind of file.";

  /// What the sheet says when the version or the file is over
  /// [maxCompareBytes].
  static const String compareTooLarge = 'This file is too large to compare.';

  /// What the sheet says once a named version is saved.
  static String savedNamed(String label) => 'Saved this version as "$label".';

  /// What the sheet says once a named version is deleted.
  static const String deleted = 'Deleted the named version.';

  /// What the sheet says for a version it has no read-only viewer for.
  static const String previewUnavailable =
      "A preview isn't available for this kind of file.";

  /// What the sheet says for a version over [maxPreviewBytes].
  static const String previewTooLarge = 'This version is too large to preview.';

  /// Whether the Quark reads a version of [name] for the sheet (#4738): a
  /// word-processing document (`.docx`, `.docm`, `.odt`, `.rtf`) as the
  /// document viewer's blocks, a PowerPoint or OpenDocument presentation
  /// (`.pptx`, `.pptm`, `.ppsx`, `.odp`, #3274) as slides, or a
  /// workbook (`.xlsx`, `.xlsm`, `.ods`, `.xls`) as the `.qsheet` its import
  /// writes (#4745, #3271).
  static bool isReadByQuark(String name) => switch (fileKindForName(name)) {
    FileKind.docx || FileKind.xlsx => true,
    _ => opensInPresentationViewer(name),
  };

  /// What the sheet says once a restore has landed.
  static const String restored =
      'Restored. What the file held is saved as "Before restore".';

  /// The file's files-relative path on the internal drive.
  final String relPath;

  /// The file's name, which also decides how a version previews.
  final String name;

  /// The file's size in bytes now.
  final int size;

  /// The controller to use and dispose, for a test; null builds the real one.
  final FileVersionsController? controller;

  /// Called once a restore has landed and the file holds the restored
  /// version; null when nothing outside the sheet holds the file open.
  final VoidCallback? onRestored;

  @override
  State<FileVersionsSheet> createState() => _FileVersionsSheetState();
}

class _FileVersionsSheetState extends State<FileVersionsSheet>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final FileVersionsController _controller =
      widget.controller ??
      FileVersionsController(
        path: widget.relPath,
        selfUserId: AppSettings.instance.userId.value,
      );
  String? _error;
  String? _notice;
  Set<String>? _compareSelectedIds;

  @override
  Future<void> refresh() => _controller.load();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _say({String? error, String? notice}) => setState(() {
    _error = error;
    _notice = notice;
  });

  Future<void> _restore(String id) async {
    final version = _controller.versionFor(id);
    if (version == null) return;
    final confirmed = await confirmDestructive(
      context,
      title: 'Restore this version?',
      body:
          '${widget.name} goes back to the version from '
          '${formatVersionTime(context, version.createdAt)}. What it '
          'holds now is saved first as "Before restore", so you can undo '
          'this.',
      keyPrefix: 'file_version_restore',
      confirmLabel: 'Restore',
      destructive: false,
    );
    if (!confirmed || !mounted) return;
    _say();
    final error = await _controller.restore(id);
    if (error == null) widget.onRestored?.call();
    if (!mounted) return;
    _say(
      error: error == null
          ? null
          : Errors.message(error, 'restore that version'),
      notice: error == null ? FileVersionsSheet.restored : null,
    );
  }

  Future<void> _saveNamed() async {
    final label = await promptForVersionName(
      context,
      maxLength: FileVersionsController.maxLabelLength,
    );
    if (label == null || !mounted) return;
    _say();
    final error = await _controller.saveNamed(label);
    if (!mounted) return;
    _say(
      error: error == null ? null : Errors.namedVersion(error),
      notice: error == null ? FileVersionsSheet.savedNamed(label) : null,
    );
  }

  Future<void> _delete(String id) async {
    final version = _controller.versionFor(id);
    if (version == null) return;
    final confirmed = await confirmDestructive(
      context,
      title: 'Delete "${version.label}"?',
      body:
          'The version from ${formatVersionTime(context, version.createdAt)} '
          'is removed from the history for good. ${widget.name} itself does '
          'not change.',
      keyPrefix: 'file_version_delete',
    );
    if (!confirmed || !mounted) return;
    _say();
    final error = await _controller.delete(id);
    if (!mounted) return;
    _say(
      error: error == null
          ? null
          : Errors.message(error, 'delete that version'),
      notice: error == null ? FileVersionsSheet.deleted : null,
    );
  }

  void _toggleCompareMode() => setState(() {
    _compareSelectedIds = _compareSelectedIds == null ? <String>{} : null;
    _error = null;
    _notice = null;
  });

  void _toggleCompareVersion(String id) {
    final selected = _compareSelectedIds;
    if (selected == null) return;
    setState(() {
      if (!selected.remove(id) && selected.length < 2) {
        selected.add(id);
      }
      _error = null;
    });
  }

  Future<void> _compareSelected() async {
    final selected = _compareSelectedIds;
    if (selected == null) return;
    final picked = [
      for (final item in _controller.items)
        if (selected.contains(item.id)) _controller.versionFor(item.id),
    ].whereType<FileVersion>().toList(growable: false);
    if (picked.length != 2) return;
    // The list is newest first, so picked[1] is earlier unless timestamps
    // say otherwise.
    final (before, after) = picked[0].createdAt.isBefore(picked[1].createdAt)
        ? (picked[0], picked[1])
        : (picked[1], picked[0]);
    await _compare(before.id, againstId: after.id);
  }

  Future<void> _compare(String id, {String? againstId}) async {
    final before = _controller.versionFor(id);
    final after = againstId == null ? null : _controller.versionFor(againstId);
    if (before == null || (againstId != null && after == null)) return;
    final name = widget.name;
    final kind = fileKindForName(name);
    final isSideBySide =
        kind == FileKind.svg ||
        kind == FileKind.pdf ||
        (kind == FileKind.image &&
            clientDecodedImageExtensions.contains(fileExtension(name)));
    final isText = switch (kind) {
      FileKind.text ||
      FileKind.code ||
      FileKind.csv ||
      FileKind.qdoc ||
      FileKind.qsheet ||
      FileKind.qslide => true,
      _ => false,
    };
    // An office document is read by the Quark, which streams it, so only
    // its text reaches the app and its size does not bound the comparison.
    final isOffice = FileVersionsSheet.isReadByQuark(name);
    final afterSize = after?.size ?? widget.size;
    final fits =
        isOffice ||
        (before.size <= FileVersionsSheet.maxCompareBytes &&
            afterSize <= FileVersionsSheet.maxCompareBytes);
    if (!(isSideBySide || isText || isOffice) || !fits) {
      _say(
        error: isSideBySide || isText
            ? FileVersionsSheet.compareTooLarge
            : FileVersionsSheet.compareUnavailable,
      );
      return;
    }
    _say();
    try {
      String text(Uint8List bytes) =>
          quarkDocumentText(kind, bytes) ??
          utf8.decode(bytes, allowMalformed: true);
      Widget side(Uint8List bytes) => kind == FileKind.pdf
          ? PdfBytesView(bytes: bytes, name: name)
          : VersionCompareImage(bytes: bytes, isSvg: kind == FileKind.svg);
      // The two sides: as bytes, unless the Quark reads them.
      final bytes = isOffice
          ? null
          : await _controller.compareContent(before.id, againstId: after?.id);
      // Their text, for every kind compared by a diff.
      final texts = isOffice
          ? await _controller.compareText(before.id, kind, againstId: after?.id)
          : isText
          ? (text(bytes!.$1), text(bytes.$2))
          : null;
      if (!mounted) return;
      String labelFor(FileVersion version) {
        final time = formatVersionTime(context, version.createdAt);
        return version.label.isEmpty ? time : '${version.label} · $time';
      }

      final beforeLabel = labelFor(before);
      final afterLabel = after == null
          ? FileVersionComparePage.nowLabel
          : labelFor(after);
      // Built before the push, so a document that does not parse is said in
      // the sheet rather than thrown from a route's build.
      final page = texts != null
          ? FileVersionComparePage.text(
              name: name,
              versionLabel: beforeLabel,
              afterLabel: afterLabel,
              lines: lineDiff(texts.$1, texts.$2),
            )
          : FileVersionComparePage.sideBySide(
              name: name,
              versionLabel: beforeLabel,
              afterLabel: afterLabel,
              before: side(bytes!.$1),
              after: side(bytes.$2),
            );
      if (after != null) {
        setState(() => _compareSelectedIds = null);
      }
      await Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => page));
    } catch (e) {
      if (mounted) {
        _say(
          error: Errors.message(
            e,
            after == null ? 'compare that version' : 'compare those versions',
          ),
        );
      }
    }
  }

  Future<void> _preview(String id) async {
    final version = _controller.versionFor(id);
    if (version == null) return;
    final name = widget.name;
    final kind = fileKindForName(name);
    if (kind == FileKind.video) {
      _say();
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => VideoViewerPage(
            url: _controller.contentUrl(id),
            name: name,
            readOnly: true,
          ),
        ),
      );
      return;
    }
    // An office document is read by the Quark, which streams it, so its
    // size does not bound the preview.
    final isOffice = FileVersionsSheet.isReadByQuark(name);
    final hasViewer =
        isOffice ||
        switch (kind) {
          FileKind.image => clientDecodedImageExtensions.contains(
            fileExtension(name),
          ),
          FileKind.svg ||
          FileKind.text ||
          FileKind.code ||
          FileKind.csv ||
          FileKind.pdf ||
          FileKind.qdoc ||
          FileKind.qsheet ||
          FileKind.qslide => true,
          _ => false,
        };
    if (!hasViewer ||
        (!isOffice && version.size > FileVersionsSheet.maxPreviewBytes)) {
      _say(
        error: hasViewer
            ? FileVersionsSheet.previewTooLarge
            : FileVersionsSheet.previewUnavailable,
      );
      return;
    }
    _say();
    // The version's bytes, for every kind the Quark does not read. Only the
    // arm that runs fetches.
    Future<Uint8List> bytes() => _controller.content(id);
    try {
      // Built before the push, so a deck that does not parse is said in the
      // sheet rather than thrown from a route's build.
      final page = switch (kind) {
        FileKind.docx => FileVersionPreviewPage(
          name: name,
          body: VersionDocumentView(
            document: await _controller.document(id),
            filePath: widget.relPath,
            version: id,
          ),
        ),
        FileKind.slideshow => FileVersionPreviewPage(
          name: name,
          body: VersionQslideView(
            presentation: await _controller.slides(id),
            partUrl: (part) =>
                previewPartUrl(part, filePath: widget.relPath, version: id),
          ),
        ),
        FileKind.xlsx => FileVersionPreviewPage(
          name: name,
          body: VersionQsheetView(bytes: await _controller.sheet(id)),
        ),
        FileKind.image => ImageViewerPage(bytes: await bytes(), name: name),
        FileKind.svg => SvgViewerPage(bytes: await bytes(), name: name),
        FileKind.pdf => PdfViewerPage.bytes(bytes: await bytes(), name: name),
        FileKind.qdoc => FileVersionPreviewPage(
          name: name,
          body: VersionQdocView(bytes: await bytes()),
        ),
        FileKind.qsheet => FileVersionPreviewPage(
          name: name,
          body: VersionQsheetView(bytes: await bytes()),
        ),
        FileKind.qslide => FileVersionPreviewPage(
          name: name,
          body: VersionQslideView(
            presentation: QslideCodec.decode(
              utf8.decode(await bytes(), allowMalformed: true),
            ),
          ),
        ),
        _ => ArchiveTextPreview(
          name: name,
          text: utf8.decode(await bytes(), allowMalformed: true),
        ),
      };
      if (!mounted) return;
      await Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => page));
    } catch (e) {
      if (mounted) _say(error: Errors.message(e, 'load that version'));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final loadError = _controller.error;
        final items = _controller.items;
        final selected = _compareSelectedIds;
        final compareSelectedIds = selected == null || items.length < 2
            ? null
            : {
                for (final item in items)
                  if (selected.contains(item.id)) item.id,
              };
        return FileVersionsPanel(
          versions: items,
          usageLabel: _controller.usageLabel,
          isLoading: isInitialLoad,
          error:
              _error ??
              (loadError == null
                  ? null
                  : Errors.message(loadError, 'load the version history')),
          notice: _notice,
          busyId: _controller.busyId,
          compareSelectedIds: compareSelectedIds,
          onPreview: _preview,
          onCompare: _compare,
          onToggleCompareMode: _toggleCompareMode,
          onToggleCompareVersion: _toggleCompareVersion,
          onCompareSelected: _compareSelected,
          onRestore: _restore,
          onDelete: _delete,
          onSaveNamed: _saveNamed,
          onRefresh: manualRefresh,
          isRefreshing: isRefreshing,
        );
      },
    );
  }
}
