import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/photo_markup.dart';
import '../theme/quark_tokens.dart';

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
    final body = Theme.of(context).textTheme.bodyMedium;
    final gap = SizedBox(height: tokens.spacingMd);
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
              Wrap(
                spacing: tokens.spacingSm,
                runSpacing: tokens.spacingSm,
                children: [
                  for (final t in PhotoMarkupTool.values)
                    ChoiceChip(
                      key: ValueKey('photo_markup_tool_${t.name}'),
                      label: Text(t.label),
                      selected: t == tool,
                      showCheckmark: false,
                      onSelected: (_) => onToolChanged(t),
                    ),
                ],
              ),
              gap,
              if (tool.colors)
                Wrap(
                  spacing: tokens.spacingSm,
                  runSpacing: tokens.spacingSm,
                  children: [
                    for (final (i, c) in PhotoMarkupMark.palette.indexed)
                      Semantics(
                        button: true,
                        selected: c == color,
                        label: 'Color ${i + 1}',
                        child: InkResponse(
                          key: ValueKey('photo_markup_color_$i'),
                          onTap: () => onColorChanged(c),
                          radius: 22,
                          // A 48dp target around the 36dp swatch.
                          child: SizedBox.square(
                            dimension: 48,
                            child: Center(
                              child: Container(
                                width: 36,
                                height: 36,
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
                  ],
                ),
              if (tool.draws)
                Row(
                  children: [
                    Text(isText ? 'Text size' : 'Width', style: body),
                    Expanded(
                      child: Slider(
                        key: ValueKey(
                          isText
                              ? 'photo_markup_text_size'
                              : 'photo_markup_width',
                        ),
                        value: (isText ? textSize : width).clamp(min, max),
                        min: min,
                        max: max,
                        onChanged: isText ? onTextSizeChanged : onWidthChanged,
                      ),
                    ),
                  ],
                ),
              if (tool == PhotoMarkupTool.signature && onDrawSignature != null)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    key: const ValueKey('photo_markup_signature_draw'),
                    onPressed: onDrawSignature,
                    icon: const Icon(QuarkIcons.edit_outlined),
                    label: Text(
                      hasSignature ? 'Change signature' : 'Draw signature',
                    ),
                  ),
                ),
              Text(
                switch (tool) {
                  PhotoMarkupTool.pen || PhotoMarkupTool.highlighter =>
                    'Draw on the photo with your finger, a pen or the mouse.',
                  PhotoMarkupTool.arrow =>
                    'Drag from where the arrow starts to what it points at.',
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
                key: const ValueKey('photo_markup_hint'),
                style: body?.copyWith(color: tokens.mutedForeground),
              ),
              Wrap(
                spacing: tokens.spacingSm,
                children: [
                  TextButton.icon(
                    key: const ValueKey('photo_markup_undo'),
                    onPressed: onUndo,
                    icon: const Icon(QuarkIcons.undo),
                    label: const Text('Undo'),
                  ),
                  TextButton.icon(
                    key: const ValueKey('photo_markup_redo'),
                    onPressed: onRedo,
                    icon: const Icon(QuarkIcons.redo),
                    label: const Text('Redo'),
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
