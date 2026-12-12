import 'package:material_ui/material_ui.dart';

import '../../theme/reduce_motion.dart';

/// One of the live frame strip's Previous frame and Next frame buttons: a 44 x 44
/// target, the single-pointer alternative to dragging (WCAG 2.5.7), that
/// shrinks to 0.96 while pressed. Disabled, or under reduced motion, it does
/// not move.
class LiveFrameStepButton extends StatefulWidget {
  /// Creates the button.
  const LiveFrameStepButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    super.key,
  });

  /// The glyph.
  final IconData icon;

  /// What a tap does, also the button's accessible name.
  final String tooltip;

  /// Steps the strip. Null disables the button.
  final VoidCallback? onPressed;

  @override
  State<LiveFrameStepButton> createState() => _LiveFrameStepButtonState();
}

class _LiveFrameStepButtonState extends State<LiveFrameStepButton> {
  bool _pressed = false;

  void _setPressed(bool pressed) {
    if (_pressed != pressed) setState(() => _pressed = pressed);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null;
    final still = reduceMotionOf(context);
    return Listener(
      onPointerDown: enabled ? (_) => _setPressed(true) : null,
      onPointerUp: (_) => _setPressed(false),
      onPointerCancel: (_) => _setPressed(false),
      child: AnimatedScale(
        scale: _pressed && enabled && !still ? 0.96 : 1,
        duration: const Duration(milliseconds: 150),
        curve: Curves.easeOut,
        child: IconButton(
          tooltip: widget.tooltip,
          onPressed: widget.onPressed,
          icon: Icon(widget.icon),
          constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
        ),
      ),
    );
  }
}
