import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/key_photo_controller.dart';
import 'package:quark/models/photo_metadata.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/widgets/key_photo/key_photo_finish_bar.dart';
import 'package:quark/widgets/key_photo/key_photo_preview.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// What the key photo picker did: [keyFrame] is the new key photo, or null
/// when the photo went back to the camera's still.
typedef KeyPhotoOutcome = ({PhotoKeyFrame? keyFrame});

/// Chooses a Live Photo's key photo by scrubbing through its motion (#4159).
///
/// The paused motion sits where the still does, the [LiveFrameStrip] under
/// it moves it a frame at a time, and **Make key photo** renders the frame
/// under the handle and sends it to the Quark, which shows it everywhere the
/// photo appears. **Reset to original** puts the camera's still back. A
/// person who may only view the photo chooses for themselves.
///
/// It is a drill-down from the photo viewer, pushed over it. It pops with a
/// [KeyPhotoOutcome] when the key photo changed, or null. Leaving after the
/// handle moved asks first.
class KeyPhotoPage extends StatefulWidget {
  const KeyPhotoPage({
    super.key,
    required this.relPath,
    this.serial,
    required this.motionUrl,
    required this.still,
    this.rotationQuarters = 0,
    this.current,
    this.controller,
  });

  /// The photo's path on its drive.
  final String relPath;

  /// The drive's serial, null for the internal one.
  final String? serial;

  /// Where the photo's motion streams from.
  final Uri motionUrl;

  /// The photo as the viewer shows it, drawn while the motion loads.
  final ImageProvider still;

  /// The photo's saved rotation, in quarter turns clockwise.
  final int rotationQuarters;

  /// The key photo the photo has now, null for the camera's still.
  final PhotoKeyFrame? current;

  /// Replaces the controller the page makes, for a test.
  final KeyPhotoController? controller;

  @override
  State<KeyPhotoPage> createState() => _KeyPhotoPageState();
}

class _KeyPhotoPageState extends State<KeyPhotoPage> {
  late final KeyPhotoController _controller =
      widget.controller ??
      KeyPhotoController(
        relPath: widget.relPath,
        serial: widget.serial,
        motionUrl: widget.motionUrl,
        current: widget.current,
      );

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
    if (_controller.hasChanges) {
      final discard = await confirmAction(
        context,
        title: 'Discard your change?',
        message: 'The photo keeps the key photo it has.',
        confirmLabel: 'Discard',
        cancelLabel: 'Keep editing',
        keyPrefix: 'live_key_photo_discard',
      );
      if (discard != true) return;
    }
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _save() async {
    if (!_controller.canSave) return;
    final saved = await _controller.save();
    if (!mounted) return;
    if (saved != null) {
      Navigator.of(context).pop<KeyPhotoOutcome>((keyFrame: saved));
      return;
    }
    showMessage(
      context,
      Errors.message(_controller.error, 'save the key photo'),
    );
  }

  Future<void> _reset() async {
    final reset = await _controller.resetToOriginal();
    if (!mounted) return;
    if (reset) {
      Navigator.of(context).pop<KeyPhotoOutcome>((keyFrame: null));
      return;
    }
    showMessage(
      context,
      Errors.message(_controller.error, 'reset the key photo'),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _controller,
    builder: (context, _) {
      final controller = _controller;
      final status = controller.status;
      final ready =
          status != KeyPhotoStatus.loading &&
          status != KeyPhotoStatus.unplayable;
      final saving = status == KeyPhotoStatus.saving;
      return PopScope(
        canPop: !controller.hasChanges && !saving,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && !saving) _cancel();
        },
        child: Scaffold(
          appBar: AppBar(
            automaticallyImplyLeading: false,
            title: const Text('Key photo'),
          ),
          body: SafeArea(
            child: Column(
              children: [
                Expanded(
                  child: KeyPhotoPreview(
                    still: widget.still,
                    player: ready ? controller.player : null,
                    unplayable: status == KeyPhotoStatus.unplayable,
                    rotationQuarters: widget.rotationQuarters,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: LiveFrameStrip(
                    duration: controller.duration,
                    frameCount: controller.frameCount,
                    position: controller.position,
                    keyPosition: widget.current?.offset,
                    tileBuilder: (context, index, count) =>
                        switch (controller.tile(index, count)) {
                          final jpeg? => Image.memory(
                            jpeg,
                            fit: BoxFit.cover,
                            gaplessPlayback: true,
                          ),
                          null => null,
                        },
                    onScrub: controller.scrubTo,
                    onScrubEnd: controller.scrubTo,
                    onStep: controller.step,
                    onSubmit: _save,
                    isLoading: !ready,
                    enabled: !saving,
                  ),
                ),
                KeyPhotoFinishBar(
                  canSave: controller.canSave,
                  isSaving: saving,
                  onCancel: _cancel,
                  onSave: _save,
                  onReset: widget.current == null ? null : _reset,
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
