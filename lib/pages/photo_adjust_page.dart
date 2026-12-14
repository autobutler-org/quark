import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_adjust_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/photo_edit_dialogs.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The photo adjustments editor: highlights, shadows, whites, blacks, local
/// contrast, vibrance and tint (#4204), levels and curves for RGB or each
/// channel (#4536), and the hue, saturation and luminance of eight color
/// bands (#4537), previewed as the Quark will render them, then
/// **Save** over the photo or **Save as copy**.
///
/// Around the sliders sit the workflow tools (#4205): the account's presets,
/// undo and redo with the session's history, and Show original to compare.
/// The keyboard has Ctrl or Cmd+Z, Ctrl or Cmd+Shift+Z, and `\`. Above
/// them, the time-savers (#4197): **Auto**, levels chosen from the photo's
/// own histogram and pressed again to put back what it replaced, and
/// **Copy edits** and **Paste edits**, which carry the adjustments to
/// another photo or, from the Photos selection bar, to many.
///
/// It is a drill-down from the photo viewer, pushed over it. It pops with
/// the path of the file that holds the edit, or null when nothing was saved.
/// Leaving with changes asks first.
class PhotoAdjustPage extends StatefulWidget {
  const PhotoAdjustPage({
    required this.relPath,
    this.serial,
    this.controller,
    super.key,
  });

  /// The photo's path on its drive.
  final String relPath;

  /// The drive's serial, null for the internal one.
  final String? serial;

  /// Replaces the controller the page makes, for a test.
  final PhotoAdjustController? controller;

  @override
  State<PhotoAdjustPage> createState() => _PhotoAdjustPageState();
}

class _PhotoAdjustPageState extends State<PhotoAdjustPage> {
  late final PhotoAdjustController _controller =
      widget.controller ??
      PhotoAdjustController(relPath: widget.relPath, serial: widget.serial);

  @override
  void initState() {
    super.initState();
    _controller.load();
    _controller.loadPresets();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _cancel() async {
    if (_controller.hasChanges && !await confirmDiscardPhotoEdit(context)) {
      return;
    }
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _save({required bool asCopy}) async {
    try {
      final saved = await _controller.save(asCopy: asCopy);
      if (mounted) Navigator.of(context).pop(saved);
    } catch (e) {
      if (mounted) showMessage(context, Errors.message(e, 'save the photo'));
    }
  }

  Future<void> _toggleAuto() async {
    try {
      if (!await _controller.toggleAuto() && mounted) {
        showMessage(context, 'This photo already looks balanced.');
      }
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'auto-fix the photo'));
      }
    }
  }

  void _copyEdits() {
    _controller.copyEdits();
    showMessage(
      context,
      'Copied the edits. Paste them in another photo, or select photos and '
      'choose Paste edits.',
    );
  }

  Future<void> _savePreset() async {
    final name = await promptForPresetName(context);
    if (name == null || !mounted) return;
    try {
      await _controller.savePreset(name);
      if (mounted) showMessage(context, 'Saved the preset "$name"');
    } catch (e) {
      if (mounted) showMessage(context, Errors.preset(e, 'save the preset'));
    }
  }

  Future<void> _renamePreset(PhotoPreset preset) async {
    final name = await promptForPresetName(context, initialName: preset.name);
    if (name == null || name == preset.name || !mounted) return;
    try {
      await _controller.renamePreset(preset, name);
    } catch (e) {
      if (mounted) showMessage(context, Errors.preset(e, 'rename the preset'));
    }
  }

  Future<void> _deletePreset(PhotoPreset preset) async {
    if (!await confirmDeletePreset(context, preset) || !mounted) return;
    try {
      await _controller.deletePreset(preset);
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'delete the preset'));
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
        final presetsError = controller.presetsError;
        return PopScope(
          canPop: !controller.hasChanges && !controller.isSaving,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && !controller.isSaving) _cancel();
          },
          child: PhotoEditShortcuts(
            onUndo: controller.undo,
            onRedo: controller.redo,
            onToggleOriginal: controller.toggleOriginal,
            child: Scaffold(
              body: SafeArea(
                child: Column(
                  children: [
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: PhotoEditHistoryBar(
                        onUndo: controller.canUndo ? controller.undo : null,
                        onRedo: controller.canRedo ? controller.redo : null,
                        showingOriginal: controller.showingOriginal,
                        onShowOriginalChanged: controller.setShowingOriginal,
                      ),
                    ),
                    Expanded(
                      flex: 3,
                      child: PhotoAdjustPreview(
                        image: controller.shownPreview,
                        isUpdating: controller.isPreviewing,
                        error: previewError == null
                            ? null
                            : Errors.message(previewError, 'show the photo'),
                      ),
                    ),
                    Flexible(
                      flex: 2,
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            PhotoAdjustQuickActions(
                              autoOn: controller.isAutoOn,
                              autoLoading: controller.isAutoLoading,
                              autoValues: controller.autoValues,
                              onAuto: _toggleAuto,
                              onCopy: controller.canCopyEdits
                                  ? _copyEdits
                                  : null,
                              onPaste: controller.canPasteEdits
                                  ? controller.pasteEdits
                                  : null,
                            ),
                            PhotoPresetList(
                              presets: controller.presets,
                              isLoading: controller.presetsLoading,
                              error: presetsError == null
                                  ? null
                                  : Errors.message(
                                      presetsError,
                                      'load your presets',
                                    ),
                              onSave: controller.hasChanges
                                  ? _savePreset
                                  : null,
                              onApply: controller.applyPreset,
                              onRename: _renamePreset,
                              onDelete: _deletePreset,
                            ),
                            PhotoAdjustControls(
                              adjustments: controller.adjustments,
                              onChanged: controller.setAdjustments,
                              onChangeEnd: controller.endAdjusting,
                              channels: controller.channels,
                              onChannelChanged: controller.setChannel,
                              hslBand: controller.hslBand,
                              onHslBandChanged: controller.setHslBand,
                            ),
                            PhotoEditHistoryList(
                              steps: controller.historyLabels,
                              currentIndex: controller.historyIndex,
                              onSelect: controller.goToStep,
                            ),
                          ],
                        ),
                      ),
                    ),
                    PhotoEditFinishBar(
                      hasChanges:
                          controller.hasChanges && controller.preview != null,
                      isSaving: controller.isSaving,
                      onCancel: _cancel,
                      onSaveCopy: () => _save(asCopy: true),
                      onSave: controller.canSaveOver
                          ? () => _save(asCopy: false)
                          : null,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
