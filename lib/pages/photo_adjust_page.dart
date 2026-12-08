import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_adjust_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/photo_edit_dialogs.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The light and color editor (#4204): highlights, shadows, whites, blacks,
/// local contrast, vibrance and tint, previewed as the Quark will render
/// them, then **Save** over the photo or **Save as copy**.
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

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final controller = _controller;
        final previewError = controller.previewError;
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
                    child: PhotoAdjustPreview(
                      image: controller.preview,
                      isUpdating: controller.isPreviewing,
                      error: previewError == null
                          ? null
                          : Errors.message(previewError, 'show the photo'),
                    ),
                  ),
                  Flexible(
                    flex: 2,
                    child: SingleChildScrollView(
                      child: PhotoAdjustControls(
                        adjustments: controller.adjustments,
                        onChanged: controller.setAdjustments,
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
        );
      },
    );
  }
}
