import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_markup_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/photo_edit_dialogs.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The markup editor (#4196): draw on a photo with a pen or a highlighter,
/// add arrows, rectangles and ellipses in a color and a width, erase a mark,
/// undo and redo, then **Save** over the photo or **Save as copy**.
///
/// It is a drill-down from the photo viewer, pushed over it. It pops with
/// the path of the file that holds the edit, or null when nothing was saved.
/// Leaving with changes asks first.
class PhotoMarkupPage extends StatefulWidget {
  const PhotoMarkupPage({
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
  final PhotoMarkupController? controller;

  @override
  State<PhotoMarkupPage> createState() => _PhotoMarkupPageState();
}

class _PhotoMarkupPageState extends State<PhotoMarkupPage> {
  late final PhotoMarkupController _controller =
      widget.controller ??
      PhotoMarkupController(relPath: widget.relPath, serial: widget.serial);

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
                    child: PhotoMarkupCanvas(
                      image: controller.preview,
                      error: loadError == null
                          ? null
                          : Errors.photoEdit(loadError, 'load the photo'),
                      marks: controller.marks,
                      tool: controller.tool,
                      color: controller.color,
                      width: controller.width,
                      onMarkDrawn: controller.addMark,
                      onMarkErased: controller.erase,
                    ),
                  ),
                  Flexible(
                    flex: 2,
                    child: SingleChildScrollView(
                      child: PhotoMarkupControls(
                        tool: controller.tool,
                        color: controller.color,
                        width: controller.width,
                        onToolChanged: controller.setTool,
                        onColorChanged: controller.setColor,
                        onWidthChanged: controller.setWidth,
                        onUndo: controller.canUndo ? controller.undo : null,
                        onRedo: controller.canRedo ? controller.redo : null,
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
