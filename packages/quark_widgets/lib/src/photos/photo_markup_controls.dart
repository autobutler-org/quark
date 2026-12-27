import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../layout/quark_bar_icon_button.dart';
import '../models/photo_markup.dart';
import '../theme/quark_tokens.dart';
import 'photo_edit_panel/photo_edit_panel_footer.dart';
import 'photo_edit_panel/photo_edit_slider_row.dart';
import 'photo_markup_controls/photo_markup_tool_row.dart';

/// The controls of the markup editor (#4196): pen, highlighter, arrow,
/// rectangle, ellipse, text (#4641), signature or eraser, the color and
/// width of the next mark or the size of the next text box, undo and redo,
/// and a hint for the tool picked.
///
/// The colors are [PhotoMarkupMark.palette]. The width slider runs from
/// [PhotoMarkupMark.minWidth] to [PhotoMarkupMark.maxWidth] of the photo's
/// long side, and with the text tool a text size slider takes its place,
/// from [PhotoMarkupMark.minTextSize] to [PhotoMarkupMark.maxTextSize]; the
/// eraser has none of them, and the signature only a color, its line
/// growing with the size it is placed at. Every mark drawn and every mark
/// erased is a step that [onUndo] and [onRedo] walk.
///
/// Each kind of control keeps to one line (#5492): the tools in a row that
/// scrolls sideways, the colors in a row of equal shares, the slider beside
/// its name, and a closing row with the hint on the left and Undo and Redo
/// on the right, in the same corner whatever tool is picked.
///
/// With the signature picked (#4642), a button calls [onDrawSignature] to
/// open the pad: "Draw signature" while [hasSignature] is false, "Change
/// signature" after. A null [onDrawSignature] leaves it out.
///
/// The settings and the history are the caller's: values in, callbacks out.
/// A null [onUndo] or [onRedo] disables its button.
///
/// Key prefixes: `photo_markup_tool_<name>` on each tool, named as
/// [PhotoMarkupTool] (`photo_markup_tool_pen`), `photo_markup_color_<index>`
/// on each swatch, `photo_markup_width`, `photo_markup_text_size`,
/// `photo_markup_hint`, `photo_markup_signature_draw`, `photo_markup_undo`
/// and `photo_markup_redo`.
///
/// ```dart
/// PhotoMarkupControls(
///   tool: controller.tool,
///   color: controller.color,
///   width: controller.width,
///   onToolChanged: controller.setTool,
///   onColorChanged: controller.setColor,
///   onWidthChanged: controller.setWidth,
///   textSize: controller.textSize,
///   onTextSizeChanged: controller.setTextSize,
///   onUndo: controller.canUndo ? controller.undo : null,
///   onRedo: controller.canRedo ? controller.redo : null,
///   hasSignature: controller.signature != null,
///   onDrawSignature: drawSignature,
/// );
/// ```
class PhotoMarkupControls extends StatelessWidget {
  /// Creates the controls.
  const PhotoMarkupControls({
    required this.tool,
    required this.color,
    required this.width,
    required this.onToolChanged,
    required this.onColorChanged,
    required this.onWidthChanged,
    this.textSize = PhotoMarkupMark.defaultTextSize,
    this.onTextSizeChanged,
    this.onUndo,
    this.onRedo,
    this.hasSignature = false,
    this.onDrawSignature,
    super.key,
  });

  /// The most width one color takes in the row of colors.
  static const double swatchSlot = 56;

  /// What a drag on the photo does.
  final PhotoMarkupTool tool;

  /// The next mark's color.
  final Color color;

  /// The next mark's width, as a fraction of the photo's long side.
  final double width;

  /// Called with the tool picked.
  final ValueChanged<PhotoMarkupTool> onToolChanged;

  /// Called with the color picked.
  final ValueChanged<Color> onColorChanged;

  /// Called with the width as the slider moves.
  final ValueChanged<double> onWidthChanged;

  /// The next text box's size, its em as a fraction of the photo's long
  /// side.
  final double textSize;

  /// Called with the text size as its slider moves. Null disables it.
  final ValueChanged<double>? onTextSizeChanged;

  /// Takes back the last step. Null disables Undo.
  final VoidCallback? onUndo;

  /// Puts back the step last undone. Null disables Redo.
  final VoidCallback? onRedo;

  /// Whether the account has a saved signature to place.
  final bool hasSignature;

  /// Opens the pad to draw the signature, or draw it again. Null leaves the
  /// button out.
  final VoidCallback? onDrawSignature;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final isText = tool == PhotoMarkupTool.text;
    final (min, max) = isText
        ? (PhotoMarkupMark.minTextSize, PhotoMarkupMark.maxTextSize)
        : (PhotoMarkupMark.minWidth, PhotoMarkupMark.maxWidth);
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: tokens.spacingLg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PhotoMarkupToolRow(tool: tool, onChanged: onToolChanged),
              if (tool.colors)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: swatchSlot * PhotoMarkupMark.palette.length,
                    ),
                    child: Row(
                      children: [
                        for (final (i, c) in PhotoMarkupMark.palette.indexed)
                          Expanded(
                            child: Semantics(
                              button: true,
                              selected: c == color,
                              label: 'Color ${i + 1}',
                              child: InkResponse(
                                mouseCursor: WidgetStateMouseCursor.clickable,
                                key: ValueKey('photo_markup_color_$i'),
                                onTap: () => onColorChanged(c),
                                radius: 22,
                                child: SizedBox(
                                  height: 48,
                                  child: Center(
                                    child: Container(
                                      width: 32,
                                      height: 32,
                                      decoration: BoxDecoration(
                                        color: c,
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: c == color
                                              ? tokens.primary
                                              : tokens.border,
                                          width: c == color ? 3 : 1,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              if (tool.draws)
                PhotoEditSliderRow(
                  label: isText ? 'Text size' : 'Width',
                  sliderKey: ValueKey(
                    isText ? 'photo_markup_text_size' : 'photo_markup_width',
                  ),
                  value: isText ? textSize : width,
                  min: min,
                  max: max,
                  onChanged: isText ? onTextSizeChanged : onWidthChanged,
                ),
              if (tool == PhotoMarkupTool.signature && onDrawSignature != null)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: OutlinedButton.icon(
                    key: const ValueKey('photo_markup_signature_draw'),
                    onPressed: onDrawSignature,
                    icon: const Icon(QuarkIcons.edit_outlined, size: 18),
                    label: Text(
                      hasSignature ? 'Change signature' : 'Draw signature',
                    ),
                  ),
                ),
              SizedBox(height: tokens.spacingXs),
              PhotoEditPanelFooter(
                message: switch (tool) {
                  PhotoMarkupTool.pen ||
                  PhotoMarkupTool.highlighter => 'Draw on the photo.',
                  PhotoMarkupTool.arrow =>
                    'Drag from the arrow\'s start to what it points at.',
                  PhotoMarkupTool.rectangle ||
                  PhotoMarkupTool.ellipse => 'Drag across what to outline.',
                  PhotoMarkupTool.text =>
                    'Tap the photo to add text. Tap a box to change it, or '
                        'drag it to move it.',
                  PhotoMarkupTool.signature =>
                    hasSignature
                        ? 'Tap the photo to place your signature, '
                              'or drag to size it.'
                        : 'Draw your signature once, then place it on '
                              'any photo.',
                  PhotoMarkupTool.eraser =>
                    'Tap or drag over a mark to erase it.',
                },
                messageKey: const ValueKey('photo_markup_hint'),
                actions: [
                  QuarkBarIconButton(
                    key: const ValueKey('photo_markup_undo'),
                    icon: QuarkIcons.undo,
                    tooltip: 'Undo',
                    onPressed: onUndo,
                  ),
                  QuarkBarIconButton(
                    key: const ValueKey('photo_markup_redo'),
                    icon: QuarkIcons.redo,
                    tooltip: 'Redo',
                    onPressed: onRedo,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
