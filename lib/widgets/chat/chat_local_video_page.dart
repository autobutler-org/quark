import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/video_window_controller.dart';
import 'package:quark/models/video_session.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark/widgets/layout/pull_to_dismiss.dart';
import 'package:quark/widgets/video_viewer/fullscreen_video_page.dart';
import 'package:quark/widgets/video_viewer/inline_video_player.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Plays the chat attachment of [session].
///
/// Uses the same surface as the file browser's video viewer. The caller
/// makes the session, on a temporary file or a blob URL. This page starts it,
/// or takes it back from the small window, and disposes it, unless the small
/// window takes it (#5840). A swipe down closes it, playing or not (#5745).
/// The bar saves the video with [onSaveToDevice] and [onSaveToFiles].
///
/// Key prefix: `chat_video_save_device` and `chat_video_save_files` on those.
class ChatLocalVideoPage extends StatefulWidget {
  /// Creates the page for [session], titled with its name.
  const ChatLocalVideoPage({
    required this.session,
    this.onSaveToDevice,
    this.onSaveToFiles,
    this.canSave = _always,
    super.key,
  });

  /// The video, its player perhaps not initialized yet.
  final VideoSession session;

  /// Saves the video to this device. Null leaves the button out.
  final VoidCallback? onSaveToDevice;

  /// Saves the video to the reader's own files. Null leaves the button out.
  final VoidCallback? onSaveToFiles;

  /// Whether the video can be saved now. False leaves both buttons out.
  final bool Function() canSave;

  static bool _always() => true;

  @override
  State<ChatLocalVideoPage> createState() => _ChatLocalVideoPageState();
}

class _ChatLocalVideoPageState extends State<ChatLocalVideoPage> {
  static VideoWindowController get _window => VideoWindowController.instance;

  bool _ready = false;
  // Whether the small window has the video.
  bool _shrunk = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final held = _window.claim(widget.session.id);
    if (identical(held, widget.session)) {
      // The small window shows the picture for the rest of this frame.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _ready = true);
      });
    } else {
      // The same attachment, opened twice before it had decrypted.
      if (held != null) unawaited(_window.close(held));
      _open();
    }
  }

  Future<void> _open() async {
    final player = widget.session.player;
    try {
      await player.initialize();
      if (!mounted) return;
      _window.own(widget.session);
      await player.play();
    } catch (e) {
      // A player that never came to be never finishes being disposed either,
      // which is what this otherwise waits for.
      unawaited(widget.session.release?.call());
      if (!mounted) return;
      setState(() => _error = Errors.message(e, 'play the video'));
      return;
    }
    if (mounted) setState(() => _ready = true);
  }

  void _close() => Navigator.of(context).pop();

  /// Goes back to the chat and leaves the video playing in the small window
  /// (#5840).
  void _shrink() {
    final page = widget;
    final navigator = Navigator.of(context);
    page.session.expand = () => unawaited(
      navigator.push(MaterialPageRoute<void>(builder: (_) => page)),
    );
    setState(() => _shrunk = true);
    _window.shrink(page.session);
    _close();
  }

  @override
  void dispose() {
    if (!_shrunk) unawaited(_window.close(widget.session));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.session.player;
    final spacing = QuarkTokens.of(context).spacingSm;
    return Scaffold(
      appBar: ChromeAppBar(
        title: Text(widget.session.name),
        actions: [
          Padding(
            padding: EdgeInsetsDirectional.only(end: spacing),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: spacing,
              children: [
                if (widget.onSaveToDevice != null && widget.canSave())
                  QuarkBarIconButton(
                    key: const ValueKey('chat_video_save_device'),
                    icon: QuarkIcons.download_outlined,
                    tooltip: 'Save to device',
                    onPressed: widget.onSaveToDevice,
                  ),
                if (widget.onSaveToFiles != null && widget.canSave())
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
      body: _shrunk
          ? const SizedBox.expand()
          : !_ready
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
                frameKey: widget.session.pictureKey,
                onSmallWindow: _shrink,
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
