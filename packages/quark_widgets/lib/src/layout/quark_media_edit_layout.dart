import 'package:material_ui/material_ui.dart';

import 'quark_display_features.dart';

/// The body of a photo or video editor: the picture on top, the tool's
/// controls under it, and the row that finishes the edit along the bottom.
///
/// The picture is the point of the screen, so [canvas] takes every pixel
/// the rest does not need. [controls] take their own height and no more: a
/// tool with one row of buttons leaves the picture nearly the whole screen.
/// A tool with more controls than fit stops at [maxControlsShare] of the
/// height and scrolls inside that box, so a long list of sliders never
/// pushes the picture off a phone. The optional [header], such as an undo
/// bar, sits above the picture, and [finishBar] stays pinned at the bottom.
/// The optional [toolBar], such as the tabs that switch between an editor's
/// tools, sits between the picture and the controls and does not scroll
/// with them, so the way to another tool is always on screen.
///
/// Key prefixes: `media_edit_layout_controls` on the scrolling controls box.
///
/// ```dart
/// QuarkMediaEditLayout(
///   canvas: PhotoGeometryCanvas(image: image, geometry: geometry),
///   controls: PhotoGeometryControls(
///     geometry: geometry,
///     tool: tool,
///     onToolChanged: setTool,
///     onChanged: setGeometry,
///   ),
///   finishBar: PhotoEditFinishBar(
///     hasChanges: hasChanges,
///     onCancel: cancel,
///     onSaveCopy: saveCopy,
///     onSave: save,
///   ),
/// );
/// ```
class QuarkMediaEditLayout extends StatelessWidget {
  /// Creates the editor body.
  const QuarkMediaEditLayout({
    required this.canvas,
    required this.controls,
    required this.finishBar,
    this.header,
    this.toolBar,
    super.key,
  });

  /// The most of the body's height [controls] may take before they scroll.
  static const double maxControlsShare = 0.4;

  /// Shown above the picture at its own height, such as an undo bar.
  final Widget? header;

  /// The picture being edited. Fills whatever height is left.
  final Widget canvas;

  /// Shown between the picture and [controls] at its own height, such as
  /// the tabs that pick the open tool. Stays put while the controls scroll.
  final Widget? toolBar;

  /// The open tool's controls. Laid out at their own height, and scrolled
  /// once that passes [maxControlsShare] of the body.
  final Widget controls;

  /// The row that ends the edit, such as Cancel, Save as copy and Save.
  final Widget finishBar;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final tabletop = QuarkDisplayFeatures.of(context).tabletopSplitFor(
          bodyHeight: constraints.maxHeight,
          bottomInset: MediaQuery.viewInsetsOf(context).bottom,
        );
        if (tabletop != null &&
            tabletop.topHeight > 0 &&
            tabletop.bottomHeight > 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: tabletop.topHeight,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ?header,
                    Expanded(child: canvas),
                  ],
                ),
              ),
              SizedBox(height: tabletop.seamHeight),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ?toolBar,
                    Flexible(
                      child: SingleChildScrollView(
                        key: const ValueKey('media_edit_layout_controls'),
                        child: controls,
                      ),
                    ),
                    finishBar,
                  ],
                ),
              ),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ?header,
            Expanded(child: canvas),
            ?toolBar,
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: constraints.maxHeight * maxControlsShare,
              ),
              child: SingleChildScrollView(
                key: const ValueKey('media_edit_layout_controls'),
                child: controls,
              ),
            ),
            finishBar,
          ],
        );
      },
    );
  }
}
