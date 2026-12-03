import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/animation_editor_controller.dart';
import 'package:quark/models/montage_photo.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/overlay_history.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark/widgets/montage/montage_photo_image.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Makes an animated GIF from two to thirty photos (#4190): the animation
/// played from the photos' previews above its order, speed and mode
/// controls, and Save, which has the Quark render it from the originals as a
/// new GIF beside the first photo. The photos are not changed.
///
/// Opened over the grid with [open], which answers the saved GIF, or null
/// when the editor was closed without saving.
class AnimationEditorPage extends StatefulWidget {
  /// Creates the editor around [controller], which it disposes.
  const AnimationEditorPage({required this.controller, super.key});

  /// The editor's state.
  final AnimationEditorController controller;

  /// Opens the editor on [photos], in the order given.
  static Future<MontageResult?> open(
    BuildContext context, {
    required List<MontagePhoto> photos,
  }) => pushWithBrowserBack<MontageResult>(
    context,
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => AnimationEditorPage(
        controller: AnimationEditorController(photos: photos),
      ),
    ),
  );

  @override
  State<AnimationEditorPage> createState() => _AnimationEditorPageState();
}

class _AnimationEditorPageState extends State<AnimationEditorPage> {
  AnimationEditorController get _controller => widget.controller;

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
      if (mounted) {
        showMessage(context, Errors.message(e, 'make the animated GIF'));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) => Scaffold(
        appBar: ChromeAppBar(
          title: const Text('Make an animated GIF'),
          actions: [
            QuarkBarChip(
              key: const ValueKey('animation_save'),
              icon: QuarkIcons.check,
              label: _controller.isSaving ? 'Saving…' : 'Save',
              tooltip: 'Save the animated GIF as a new file',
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
                  child: AnimationPreview(
                    frameCount: _controller.frameCount,
                    frameDelay: _controller.frameDelay,
                    bounce: _controller.bounce,
                    aspect: _controller.frameAspect,
                    frameBuilder: (context, frame) => MontagePhotoImage(
                      preview: _controller.previews[_controller.photoAt(frame)],
                    ),
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 300),
                child: SingleChildScrollView(
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 720),
                      child: AnimationControls(
                        frameCount: _controller.frameCount,
                        frameBuilder: (context, frame) => MontagePhotoImage(
                          preview:
                              _controller.previews[_controller.photoAt(frame)],
                          fit: BoxFit.cover,
                        ),
                        onReorder: _controller.reorder,
                        frameDelay: _controller.frameDelay,
                        onFrameDelayChanged: _controller.setFrameDelay,
                        bounce: _controller.bounce,
                        onBounceChanged: _controller.setBounce,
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
