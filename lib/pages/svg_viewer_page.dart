import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/image_viewer/photo_pull.dart';
import 'package:quark/widgets/layout/embedded_file_pane_scope.dart';
import 'package:quark/widgets/layout/file_viewer_chrome.dart';
import 'package:quark/widgets/layout/pull_to_dismiss.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/image_viewer_config.dart';
import 'package:quark/utils/svg_viewport.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A full-screen viewer for a single SVG.
///
/// SVG is XML rather than a raster codec, so it cannot go through
/// `ImageViewerPage`, whose `Image.memory` only decodes PNG/JPEG/GIF/WebP/BMP
/// and shows a broken image for anything else (#1806). [SvgPicture] renders the
/// markup instead, and [QuarkZoomView] gives the photo viewer's pinch and
/// double-tap zoom. A swipe down closes it, as it does a photo, except zoomed
/// in or in the split view (#5730).
///
/// A [QuarkCheckerboard] sits behind the artwork so transparent regions read as
/// transparent rather than as the page background — and it sits outside the
/// [QuarkZoomView], so the backdrop stays put while the artwork pans and
/// zooms over it.
///
/// The artwork is scaled to fill the body whatever size it declares: a vector
/// has no native resolution, so a 16 pixel icon is not shown at 16 pixels. A
/// root that declares no usable size gets one from [svgWithViewport] first.
/// Markup the decoder rejects shows an error in place of the artwork. Scripts
/// are never run and external references never fetched — `flutter_svg` draws
/// the shapes and skips the rest.
///
/// [bytes] is the raw file content and [name] the file name shown in the app
/// bar. Null [bytes] is still loading, unless [error] says why it never will.
class SvgViewerPage extends StatefulWidget {
  final Uint8List? bytes;
  final String name;

  /// Why [bytes] could not be loaded, already written for the user.
  final String? error;

  /// Closes the viewer from its back button. Null leaves the app bar's own,
  /// which pops the route this viewer was pushed on.
  final VoidCallback? onClose;

  /// The bar's buttons: Share, for a file with an address.
  final List<Widget> actions;

  const SvgViewerPage({
    super.key,
    required this.bytes,
    required this.name,
    this.error,
    this.onClose,
    this.actions = const [],
  });

  @override
  State<SvgViewerPage> createState() => _SvgViewerPageState();
}

class _SvgViewerPageState extends State<SvgViewerPage> {
  /// How far a swipe down has pulled the artwork, for the bar to fade with.
  final _pull = ValueNotifier<PhotoPull>(photoAtRest);
  bool _zoomedIn = false;

  @override
  void dispose() {
    _pull.dispose();
    super.dispose();
  }

  /// Leaves the way the bar's back button does.
  void _close() {
    final onClose = widget.onClose;
    onClose != null ? onClose() : Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final bytes = widget.bytes;
    final error = widget.error;
    final embedded = EmbeddedFilePaneScope.maybeOf(context) != null;
    return FileViewerChrome(
      name: widget.name,
      onClose: widget.onClose,
      actions: widget.actions,
      pull: _pull,
      body: switch ((bytes, error)) {
        (_, final String error) => EmptyStateWidget(
          icon: QuarkIcons.broken_image,
          headline: error,
        ),
        (null, _) => const Center(child: QuarkLoader()),
        (final Uint8List bytes, _) => PullToDismiss(
          onSwipeDown: embedded || _zoomedIn ? null : _close,
          pull: _pull,
          child: QuarkCheckerboard(
            child: QuarkZoomView(
              maxScale: ImageViewerConfig.maxZoomScale,
              onZoomedInChanged: (zoomedIn) =>
                  setState(() => _zoomedIn = zoomedIn),
              child: SvgPicture.string(
                svgWithViewport(utf8.decode(bytes, allowMalformed: true)),
                placeholderBuilder: (context) =>
                    const Center(child: QuarkLoader()),
                errorBuilder: (context, error, stackTrace) => EmptyStateWidget(
                  icon: QuarkIcons.broken_image,
                  headline: Errors.couldNot('show this SVG'),
                ),
              ),
            ),
          ),
        ),
      },
    );
  }
}
