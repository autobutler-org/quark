import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/version_retention_controller.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens the version history settings of the folder at [relPath] on the
/// internal drive, titled with its [name] (#4713).
Future<void> showFolderVersionsSheet(
  BuildContext context, {
  required String relPath,
  required String name,
}) => showQuarkSheet<void>(
  context,
  title: 'Version history · $name',
  builder: (_) => FolderVersionsSheet(relPath: relPath),
);

/// The body of a folder's version history sheet: a [VersionRetentionPanel]
/// around a [VersionRetentionController] that lives as long as the sheet is
/// open.
///
/// Saving a choice that removes versions asks first with a
/// [ConfirmDeleteDialog] that repeats what the panel says will go: how many
/// versions, from how many files, and the space it frees. The Quark then
/// removes them in a background job, so the sheet says the removal has
/// started rather than that it is done.
class FolderVersionsSheet extends StatefulWidget {
  const FolderVersionsSheet({
    required this.relPath,
    this.controller,
    super.key,
  });

  /// What the sheet says once a choice that removes nothing is saved.
  static const String saved = 'Saved.';

  /// What the sheet says once a choice that removes versions is saved.
  static const String savedRemoving =
      'Saved. Quark is removing the older versions in the background.';

  /// The folder's files-relative path on the internal drive; empty for the
  /// root.
  final String relPath;

  /// The controller to use and dispose, for a test; null builds the real one.
  final VersionRetentionController? controller;

  @override
  State<FolderVersionsSheet> createState() => _FolderVersionsSheetState();
}

class _FolderVersionsSheetState extends State<FolderVersionsSheet>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final VersionRetentionController _controller =
      widget.controller ?? VersionRetentionController(path: widget.relPath);
  String? _saveError;
  String? _notice;

  @override
  Future<void> refresh() => _controller.load();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _say({String? error, String? notice}) => setState(() {
    _saveError = error;
    _notice = notice;
  });

  Future<void> _save() async {
    final removes = _controller.removesItem;
    if (removes == null) return;
    final destructive = removes.versions > 0;
    if (destructive) {
      final confirmed = await confirmDestructive(
        context,
        title:
            'Remove ${VersionRetentionPanel.count(removes.versions, 'version')}?',
        body: VersionRetentionPanel.impactSentence(removes),
        keyPrefix: 'version_retention_confirm',
        confirmLabel: 'Remove',
      );
      if (!confirmed || !mounted) return;
    }
    _say();
    final error = await _controller.save();
    if (!mounted) return;
    _say(
      error: error == null
          ? null
          : Errors.message(error, 'save the version settings'),
      notice: error == null
          ? (destructive
                ? FolderVersionsSheet.savedRemoving
                : FolderVersionsSheet.saved)
          : null,
    );
  }

  void _clearNotice() {
    if (_notice != null || _saveError != null) _say();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final retention = _controller.retention;
        final loadError = _controller.error;
        final defaults = retention?.defaults;
        return VersionRetentionPanel(
          maxVersions: _controller.draft.maxVersions,
          maxAgeDays: _controller.draft.maxAgeDays,
          defaultMaxVersions:
              defaults?.maxVersions ?? _controller.draft.maxVersions,
          defaultMaxAgeDays:
              defaults?.maxAgeDays ?? _controller.draft.maxAgeDays,
          usage: _controller.usageItem,
          removes: _controller.removesItem,
          isLoading: retention == null && loadError == null,
          isPreviewing: _controller.isPreviewing,
          isSaving: _controller.isSaving,
          canSave: _controller.isChanged,
          error:
              _saveError ??
              (loadError == null
                  ? null
                  : Errors.message(
                      loadError,
                      retention == null
                          ? 'load the version settings'
                          : 'check what this removes',
                    )),
          notice: _notice,
          onMaxVersionsChanged: retention == null
              ? null
              : (n) {
                  _clearNotice();
                  _controller.setMaxVersions(n);
                },
          onMaxAgeDaysChanged: retention == null
              ? null
              : (d) {
                  _clearNotice();
                  _controller.setMaxAgeDays(d);
                },
          onSave: _save,
        );
      },
    );
  }
}
