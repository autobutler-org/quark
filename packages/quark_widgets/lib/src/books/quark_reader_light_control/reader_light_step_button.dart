import 'package:material_ui/material_ui.dart';

/// One of `QuarkReaderLightControl`'s large square step buttons: [icon] drawn
/// inside a [size] square `OutlinedButton`, read out and shown on hover as
/// [tooltip]. A null [onPressed] disables it.
class ReaderLightStepButton extends StatelessWidget {
  /// Creates a step button showing [icon].
  const ReaderLightStepButton({
    required this.icon,
    required this.tooltip,
    required this.size,
    required this.onPressed,
    super.key,
  });

  /// The icon drawn at the center of the button.
  final IconData icon;

  /// Plain-language action name, shown on hover and read by screen readers.
  final String tooltip;

  /// The square dimension of the button.
  final double size;

  /// Called on tap; null disables the button.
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
        child: Icon(icon),
      ),
    ),
  );
}
