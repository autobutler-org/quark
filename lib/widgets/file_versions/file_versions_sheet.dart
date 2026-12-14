import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/file_versions_controller.dart';
import 'package:quark/pages/file_version_compare_page.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/pages/svg_viewer_page.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/utils/line_diff.dart';
import 'package:quark/widgets/file_browser/archive_text_preview.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens the version history of the file at [relPath] on the internal drive,
/// titled with its [name] (#2992). [size] is the file's size now, which
/// bounds what a comparison downloads.
Future<void> showFileVersionsSheet(
  BuildContext context, {
  required String relPath,
  required String name,
  required int size,
}) => showQuarkSheet<void>(
  context,
  title: 'Version history · $name',
  builder: (_) => FileVersionsSheet(relPath: relPath, name: name, size: size),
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
/// decodes itself, SVG, and text, code and CSV as plain text. Any other kind,
/// and a version over [maxPreviewBytes], says a preview is not available.
///
/// Compare opens a [FileVersionComparePage] on the version and the file as
/// it is now: a line diff for text, code and CSV, the two side by side for
/// images and SVG. It downloads both, so either over [maxCompareBytes] says
/// the comparison is not available.
class FileVersionsSheet extends StatefulWidget {
  const FileVersionsSheet({
    required this.relPath,
    required this.name,
    required this.size,
    this.controller,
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

  Future<void> _compare(String id) async {
    final version = _controller.versionFor(id);
    if (version == null) return;
    final name = widget.name;
    final kind = fileKindForName(name);
    final isImage =
        kind == FileKind.svg ||
        (kind == FileKind.image &&
            clientDecodedImageExtensions.contains(fileExtension(name)));
    final isText =
        kind == FileKind.text || kind == FileKind.code || kind == FileKind.csv;
    final fits =
        version.size <= FileVersionsSheet.maxCompareBytes &&
        widget.size <= FileVersionsSheet.maxCompareBytes;
    if (!(isImage || isText) || !fits) {
      _say(
        error: isImage || isText
            ? FileVersionsSheet.compareTooLarge
            : FileVersionsSheet.compareUnavailable,
      );
      return;
    }
    _say();
    try {
      final (before, after) = await _controller.compareContent(id);
      if (!mounted) return;
      final time = formatVersionTime(context, version.createdAt);
      final versionLabel = version.label.isEmpty
          ? time
          : '${version.label} · $time';
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => isText
              ? FileVersionComparePage.text(
                  name: name,
                  versionLabel: versionLabel,
                  lines: lineDiff(
                    utf8.decode(before, allowMalformed: true),
                    utf8.decode(after, allowMalformed: true),
                  ),
                )
              : FileVersionComparePage.images(
                  name: name,
                  versionLabel: versionLabel,
                  before: before,
                  after: after,
                  isSvg: kind == FileKind.svg,
                ),
        ),
      );
    } catch (e) {
      if (mounted) _say(error: Errors.message(e, 'compare that version'));
    }
  }

  Future<void> _preview(String id) async {
    final version = _controller.versionFor(id);
    if (version == null) return;
    final name = widget.name;
    final kind = fileKindForName(name);
    final hasViewer = switch (kind) {
      FileKind.image => clientDecodedImageExtensions.contains(
        fileExtension(name),
      ),
      FileKind.svg || FileKind.text || FileKind.code || FileKind.csv => true,
      _ => false,
    };
    if (!hasViewer || version.size > FileVersionsSheet.maxPreviewBytes) {
      _say(
        error: hasViewer
            ? FileVersionsSheet.previewTooLarge
            : FileVersionsSheet.previewUnavailable,
      );
      return;
    }
    _say();
    try {
      final bytes = await _controller.content(id);
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => switch (kind) {
            FileKind.image => ImageViewerPage(bytes: bytes, name: name),
            FileKind.svg => SvgViewerPage(bytes: bytes, name: name),
            _ => ArchiveTextPreview(
              name: name,
              text: utf8.decode(bytes, allowMalformed: true),
            ),
          },
        ),
      );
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
        return FileVersionsPanel(
          versions: _controller.items,
          isLoading: isInitialLoad,
          error:
              _error ??
              (loadError == null
                  ? null
                  : Errors.message(loadError, 'load the version history')),
          notice: _notice,
          busyId: _controller.busyId,
          onPreview: _preview,
          onCompare: _compare,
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
