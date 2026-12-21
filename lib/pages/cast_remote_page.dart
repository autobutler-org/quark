import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/cast_controller.dart';
import 'package:quark/controllers/slideshow_controller.dart';
import 'package:quark/models/slideshow_photo.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/overlay_history.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The remote for the photos on a TV (#4191): the photo it shows, previous,
/// pause, next and stop.
///
/// The cast runs on the Quark, so closing the page leaves it going, and any
/// Cast button leads back here. The page closes itself when the cast ends.
class CastRemotePage extends StatefulWidget {
  const CastRemotePage({
    super.key,
    required this.controller,
    this.loadPhoto = loadQuarkSlide,
  });

  /// The app's casts. The page only listens; it does not dispose it.
  final CastController controller;

  /// Loads the bytes of the photo on the TV.
  final LoadSlide loadPhoto;

  /// Pushes the remote over the page at [context], and returns when it closes.
  static Future<void> open(
    BuildContext context, {
    required CastController controller,
  }) => pushWithBrowserBack<void>(
    context,
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => CastRemotePage(controller: controller),
    ),
  );

  @override
  State<CastRemotePage> createState() => _CastRemotePageState();
}

class _CastRemotePageState extends State<CastRemotePage> {
  CastController get _controller => widget.controller;

  Uint8List? _image;

  /// The photo [_image] is, or is loading for.
  String? _photoId;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _controller
      ..addListener(_onChange)
      ..watch();
    _onChange();
  }

  @override
  void dispose() {
    _controller
      ..removeListener(_onChange)
      ..unwatch();
    super.dispose();
  }

  void _onChange() {
    final cast = _controller.current;
    if (cast == null) {
      // Stopped here or elsewhere, or the TV went away.
      if (_closing) return;
      _closing = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final route = ModalRoute.of(context);
        if (route != null && route.isActive) {
          Navigator.of(context).removeRoute(route);
        }
      });
      return;
    }
    unawaited(_load(cast.serial, cast.relPath));
  }

  Future<void> _load(String serial, String relPath) async {
    final id = '$serial:$relPath';
    if (id == _photoId) return;
    _photoId = id;
    Uint8List? bytes;
    try {
      bytes = await widget.loadPhoto(
        SlideshowPhoto(
          id: id,
          name: relPath.split('/').last,
          relPath: relPath,
          serial: serial,
        ),
      );
    } catch (e) {
      // The TV has the photo; the remote works without a picture of it.
      debugPrint('[cast_remote_page.dart] photo load error: $e');
    }
    if (!mounted || id != _photoId) return;
    setState(() => _image = bytes);
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.arrowRight): _controller.next,
      const SingleActivator(LogicalKeyboardKey.arrowLeft): _controller.previous,
      const SingleActivator(LogicalKeyboardKey.space):
          _controller.togglePlaying,
    },
    child: Focus(
      autofocus: true,
      child: Scaffold(
        appBar: AppBar(title: const Text('Cast')),
        body: SafeArea(
          child: ListenableBuilder(
            listenable: _controller,
            builder: (context, _) {
              final cast = _controller.current;
              if (cast == null) return const SizedBox.shrink();
              final image = _image;
              return CastRemote(
                targetName: cast.targetName,
                image: image == null ? null : MemoryImage(image),
                isPlaying: cast.playing,
                position: cast.position,
                count: cast.count,
                error: _controller.error == null
                    ? null
                    : Errors.message(_controller.error, 'reach the TV'),
                onPlayPause: _controller.togglePlaying,
                onPrevious: _controller.previous,
                onNext: _controller.next,
                onStop: _controller.stop,
              );
            },
          ),
        ),
      ),
    ),
  );
}
