import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/collage_editor_controller.dart';
import 'package:quark/models/montage_photo.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/montage_config.dart';
import 'package:quark/utils/overlay_history.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark/widgets/montage/montage_photo_image.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Makes a collage from two to nine photos (#4190): the collage previewed
/// from the photos' previews above its layout, shape and border controls,
/// and Save, which has the Quark render it from the originals as a new JPEG
/// beside the first photo. The photos are not changed.
///
/// Opened over the grid with [open], which answers the saved collage, or
/// null when the editor was closed without saving.
class CollageEditorPage extends StatefulWidget {
  /// Creates the editor around [controller], which it disposes.
  const CollageEditorPage({required this.controller, super.key});

  /// The editor's state.
  final CollageEditorController controller;

  /// Opens the editor on [photos].
  static Future<MontageResult?> open(
    BuildContext context, {
    required List<MontagePhoto> photos,
  }) => pushWithBrowserBack<MontageResult>(
    context,
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => CollageEditorPage(
        controller: CollageEditorController(photos: photos),
      ),
    ),
  );

  @override
  State<CollageEditorPage> createState() => _CollageEditorPageState();
}

class _CollageEditorPageState extends State<CollageEditorPage> {
  CollageEditorController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _controller.previews.load();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    try {
      final result = await _controller.save();
      if (mounted) Navigator.of(context).pop(result);
    } catch (e) {
      if (mounted) showMessage(context, Errors.message(e, 'make the collage'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) => Scaffold(
        appBar: ChromeAppBar(
          title: const Text('Make a collage'),
          actions: [
            QuarkBarChip(
              key: const ValueKey('collage_save'),
              icon: QuarkIcons.check,
              label: _controller.isSaving ? 'Saving…' : 'Save',
              tooltip: 'Save the collage as a new photo',
              keepLabel: true,
              onPressed: _controller.isSaving ? null : _save,
            ),
            SizedBox(width: tokens.spacingSm),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: Padding(
                  padding: EdgeInsets.all(tokens.spacingMd),
                  child: CollageCanvas(
                    aspect: _controller.aspect.ratio,
                    layout: _controller.layout,
                    photoAspects: _controller.tileAspects,
                    crops: _controller.crops,
                    borderFraction: _controller.border,
                    borderColor: _controller.borderColor,
                    imageBuilder: (context, tile) => MontagePhotoImage(
                      preview: _controller.previews[_controller.photoIn(tile)],
                    ),
                    onCropChanged: _controller.setCrop,
                    onSwap: _controller.swap,
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 300),
                child: SingleChildScrollView(
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 720),
                      child: CollageControls(
                        layouts: _controller.layouts,
                        layout: _controller.layout,
                        onLayoutChanged: _controller.setLayout,
                        aspect: _controller.aspect,
                        onAspectChanged: _controller.setAspect,
                        borderFraction: _controller.border,
                        onBorderChanged: _controller.setBorder,
                        borderColors: MontageConfig.borderColors,
                        borderColor: _controller.borderColor,
                        onBorderColorChanged: _controller.setBorderColor,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
