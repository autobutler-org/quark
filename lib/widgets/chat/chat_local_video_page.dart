import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_voice_player_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark/widgets/layout/pull_to_dismiss.dart';
import 'package:quark/widgets/video_viewer/fullscreen_video_page.dart';
import 'package:quark/widgets/video_viewer/inline_video_player.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:video_player/video_player.dart';

/// Plays a chat attachment from the controller [open] returns.
///
/// Uses the same surface as the file browser's video viewer. The caller
/// creates the controller, from a temporary file or a blob URL, and releases
/// that source after this route pops. This page initializes, plays, and
/// disposes the controller. A swipe down closes it, playing or not (#5745).
/// The bar saves the video with [onSaveToDevice] and [onSaveToFiles].
///
/// Key prefix: `chat_video_save_device` and `chat_video_save_files` on those.
class ChatLocalVideoPage extends StatefulWidget {
  /// Creates a player titled [name] for the controller [open] returns.
  const ChatLocalVideoPage({
    required this.open,
    required this.name,
    this.onSaveToDevice,
    this.onSaveToFiles,
    super.key,
  });

  /// Creates the player. Not initialized yet.
  final VideoPlayerController Function() open;

  /// The file name shown in the title.
  final String name;

  /// Saves the video to this device. Null leaves the button out.
  final VoidCallback? onSaveToDevice;

  /// Saves the video to the reader's own files. Null leaves the button out.
  final VoidCallback? onSaveToFiles;

  @override
  State<ChatLocalVideoPage> createState() => _ChatLocalVideoPageState();
}

class _ChatLocalVideoPageState extends State<ChatLocalVideoPage> {
  VideoPlayerController? _controller;
  String? _error;

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    final controller = widget.open();
    try {
      await controller.initialize();
      ChatVoicePlayerController.instance.yieldTo(
        controller,
        () => controller.value.isPlaying,
      );
      await controller.play();
    } catch (e) {
      await controller.dispose();
      if (!mounted) return;
      setState(() => _error = Errors.message(e, 'play the video'));
      return;
    }
    if (!mounted) {
      await controller.dispose();
      return;
    }
    setState(() => _controller = controller);
  }

  void _close() => Navigator.of(context).pop();

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    final spacing = QuarkTokens.of(context).spacingSm;
    return Scaffold(
      appBar: ChromeAppBar(
        title: Text(widget.name),
        actions: [
          Padding(
            padding: EdgeInsetsDirectional.only(end: spacing),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: spacing,
              children: [
                if (widget.onSaveToDevice != null)
                  QuarkBarIconButton(
                    key: const ValueKey('chat_video_save_device'),
                    icon: QuarkIcons.download_outlined,
                    tooltip: 'Save to device',
                    onPressed: widget.onSaveToDevice,
                  ),
                if (widget.onSaveToFiles != null)
                  QuarkBarIconButton(
                    key: const ValueKey('chat_video_save_files'),
                    icon: QuarkIcons.folder,
                    tooltip: 'Save to my files',
                    onPressed: widget.onSaveToFiles,
                  ),
              ],
            ),
          ),
        ],
      ),
      body: controller == null
          ? PullToDismiss(
              onSwipeDown: _close,
              child: ColoredBox(
                // Something to take hold of beside the loader or the error.
                color: Colors.transparent,
                child: Center(
                  child: _error == null
                      ? const QuarkLoader()
                      : Padding(
                          padding: EdgeInsets.all(
                            QuarkTokens.of(context).spacingMd,
                          ),
                          child: Text(_error!, textAlign: TextAlign.center),
                        ),
                ),
              ),
            )
          : Center(
              child: InlineVideoPlayer(
                controller: controller,
                onSwipeDown: _close,
                onToggleFullscreen: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          FullscreenVideoPage(controller: controller),
                    ),
                  );
                },
              ),
            ),
    );
  }
}
