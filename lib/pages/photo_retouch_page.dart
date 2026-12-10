import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_retouch_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/photo_edit_dialogs.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The retouch editor (#4207): draw rectangles, ellipses or freehand areas
/// on a photo to blur or pixelate them, to hide a face or a house number
/// before sharing, circles around eyes to take out the red of a flash
/// (#4512), paint clone strokes that copy one place of the photo over
/// another (#4513), or brush over a spot to heal it from a nearby patch
/// (#4514), then **Save** over the photo or **Save as copy**. Every area and
/// stroke is a step of undo and redo, and a tapped one can be removed; a
/// tapped clone or heal shows where it copies from, which a drag moves.
///
/// It is a drill-down from the photo viewer, pushed over it. It pops with
/// the path of the file that holds the edit, or null when nothing was saved.
/// Leaving with changes asks first.
class PhotoRetouchPage extends StatefulWidget {
  const PhotoRetouchPage({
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
  final PhotoRetouchController? controller;

  @override
  State<PhotoRetouchPage> createState() => _PhotoRetouchPageState();
}

class _PhotoRetouchPageState extends State<PhotoRetouchPage> {
  late final PhotoRetouchController _controller =
      widget.controller ??
      PhotoRetouchController(relPath: widget.relPath, serial: widget.serial);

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
      if (mounted) showMessage(context, Errors.photoEdit(e, 'save the photo'));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final controller = _controller;
        final loadError = controller.loadError;
        return PopScope(
          canPop: !controller.hasChanges && !controller.isSaving,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && !controller.isSaving) _cancel();
          },
          child: Scaffold(
            body: SafeArea(
              child: Column(
                children: [
                  Expanded(
                    flex: 3,
                    child: PhotoRetouchCanvas(
                      image: controller.preview,
                      error: loadError == null
                          ? null
                          : Errors.photoEdit(loadError, 'load the photo'),
                      regions: controller.regions,
                      selected: controller.selected,
                      shape: controller.shape,
                      onRegionDrawn: controller.addRegion,
                      onRegionTapped: controller.select,
                      source: controller.effect.picksSource
                          ? controller.source
                          : null,
                      brushSize: controller.brush.size,
                      pickingSource: controller.isPickingSource,
                      onSourcePicked: controller.setSource,
                      onSourceMoved: controller.moveSelectedSource,
                    ),
                  ),
                  Flexible(
                    flex: 2,
                    child: SingleChildScrollView(
                      child: PhotoRetouchControls(
                        effect: controller.effect,
                        shape: controller.shape,
                        strength: controller.strength,
                        onEffectChanged: controller.setEffect,
                        onShapeChanged: controller.setShape,
                        onStrengthChanged: controller.setStrength,
                        brush: controller.brush,
                        onBrushChanged: controller.setBrush,
                        pickingSource: controller.isPickingSource,
                        onPickSource: controller.pickSource,
                        onUndo: controller.canUndo ? controller.undo : null,
                        onRedo: controller.canRedo ? controller.redo : null,
                        onRemoveSelected: controller.selected == null
                            ? null
                            : controller.removeSelected,
                      ),
                    ),
                  ),
                  PhotoEditFinishBar(
                    hasChanges: controller.hasChanges && loadError == null,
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
        );
      },
    );
  }
}
