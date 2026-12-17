import 'package:material_ui/material_ui.dart';

/// One of `QuarkReaderTextSizeControl`'s A− and A+ buttons: [glyph] drawn
/// at [glyphSize] in a [size] square, read out and shown on hover as
/// [tooltip]. A null [onPressed] disables it.
class ReaderSizeButton extends StatelessWidget {
  /// Creates the button showing [glyph].
  const ReaderSizeButton({
    required this.glyph,
    required this.glyphSize,
    required this.tooltip,
    required this.size,
    required this.onPressed,
    super.key,
  });

  /// The letters on the button.
  final String glyph;

  /// How large [glyph] is drawn; fixed, so A− stays smaller than A+.
  final double glyphSize;

  /// What the button does, for hover and screen readers.
  final String tooltip;

  /// The button's square.
  final double size;

  /// Called on a tap; null disables the button.
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    excludeFromSemantics: true,
    child: OutlinedButton(
      style: OutlinedButton.styleFrom(
        fixedSize: Size.square(size),
        minimumSize: Size.square(size),
        padding: EdgeInsets.zero,
      ),
      onPressed: onPressed,
      child: Semantics(
        label: tooltip,
        excludeSemantics: true,
        child: Text(
          glyph,
          style: TextStyle(fontSize: glyphSize, fontWeight: FontWeight.w600),
          textScaler: TextScaler.noScaling,
        ),
      ),
    ),
  );
}
