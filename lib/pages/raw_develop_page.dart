import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/raw_develop_controller.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/photo_edit_dialogs.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The camera RAW development editor (#4208): **Brightness**, **Warmth**,
/// **Bring back bright areas**, and one-tap **Auto**, with undo/redo, Show
/// original, non-destructive recipe saving (**Save**), and full-size JPEG
/// export (**Save as copy**). The original RAW file is never modified.
///
/// Pushed over the photo viewer; pops with the path of the file that holds
/// the edit ([relPath] when **Save** persists the recipe, or the new JPEG
/// copy's path when **Save as copy** succeeds), or null when canceled.
class RawDevelopPage extends StatefulWidget {
  /// Opens the RAW development editor for the photo at [relPath].
  const RawDevelopPage({
    required this.relPath,
    this.serial,
    this.controller,
    this.toolTabs,
    super.key,
  });

  /// The RAW photo's path on its drive.
  final String relPath;

  /// The drive's serial, null for the internal drive.
  final String? serial;

  /// Optional prebuilt controller for tests.
  final RawDevelopController? controller;

  /// The tabs that switch between the photo's editing tools, shown between
  /// the picture and the controls. Null when the tool is opened on its own.
  final Widget? toolTabs;

  @override
  State<RawDevelopPage> createState() => _RawDevelopPageState();
}

class _RawDevelopPageState extends State<RawDevelopPage> {
  late final RawDevelopController _controller =
      widget.controller ??
      RawDevelopController(relPath: widget.relPath, serial: widget.serial);

  @override
  void initState() {
    super.initState();
    _controller.load();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _cancel() async {
    if (_controller.hasUnsavedChanges &&
        !await confirmDiscardPhotoEdit(context)) {
      return;
    }
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _saveRecipe() async {
    try {
      await _controller.saveRecipe();
      await ThumbnailCacheManager.evictPath(
        widget.relPath,
        serial: widget.serial,
      );
      if (!mounted) return;
      Navigator.of(context).pop(widget.relPath);
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.rawDevelop(e, 'save the RAW recipe'));
      }
    }
  }

  Future<void> _saveCopy() async {
    try {
      final saved = await _controller.exportCopy();
      if (mounted) Navigator.of(context).pop(saved);
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.rawDevelop(e, 'save a developed copy'));
      }
    }
  }

  Future<void> _toggleAuto() async {
    try {
      if (!await _controller.toggleAuto() && mounted) {
        showMessage(context, 'This photo already looks balanced.');
      }
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.rawDevelop(e, 'auto-develop the photo'));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final controller = _controller;
        final previewError = controller.previewError;
        return PopScope(
          canPop: !controller.hasUnsavedChanges && !controller.isSaving,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && !controller.isSaving) _cancel();
          },
          child: PhotoEditShortcuts(
            onUndo: controller.undo,
            onRedo: controller.redo,
            onToggleOriginal: controller.toggleOriginal,
            child: Scaffold(
              body: SafeArea(
                child: QuarkMediaEditLayout(
                  toolBar: widget.toolTabs,
                  header: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: PhotoEditHistoryBar(
                      onUndo: controller.canUndo ? controller.undo : null,
                      onRedo: controller.canRedo ? controller.redo : null,
                      showingOriginal: controller.showingOriginal,
                      onShowOriginalChanged: controller.setShowingOriginal,
                    ),
                  ),
                  canvas: PhotoAdjustPreview(
                    image: controller.shownPreview,
                    isUpdating: controller.isPreviewing,
                    error: previewError == null
                        ? null
                        : Errors.rawDevelop(
                            previewError,
                            'develop the RAW photo',
                          ),
                  ),
                  controls: RawDevelopControls(
                    recipe: controller.recipe,
                    autoOn: controller.isAutoOn,
                    autoLoading: controller.isAutoLoading,
                    onAuto: _toggleAuto,
                    onChanged: controller.setRecipe,
                    onChangeEnd: controller.endAdjusting,
                  ),
                  finishBar: PhotoEditFinishBar(
                    hasChanges: controller.canFinish,
                    isSaving: controller.isSaving,
                    onCancel: _cancel,
                    onSaveCopy: _saveCopy,
                    onSave: controller.hasUnsavedChanges ? _saveRecipe : null,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
