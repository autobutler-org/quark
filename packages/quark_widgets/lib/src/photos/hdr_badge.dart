import 'package:material_ui/material_ui.dart';

/// The "HDR" chip overlaid on a photo that carries a gain map, the extra
/// brightness an HDR screen can show its highlights with.
///
/// Given [onToggle] it is a toggle between the photo in HDR and in SDR: lit
/// while [on] and struck through while not, with a tooltip saying what a tap
/// does. Without it, it only marks the photo as HDR, for a screen that can
/// show it in SDR alone, and [unavailableMessage] is its tooltip.
///
/// Its colors are fixed rather than themed, like `LiveBadge`'s: it is drawn on
/// a photograph, not on a surface.
///
/// Key: `hdr_badge`, on the tap target when [onToggle] is set.
///
/// ```dart
/// Positioned(
///   top: 12,
///   right: 12,
///   child: HdrBadge(
///     on: showHdr,
///     onToggle: () => setState(() => showHdr = !showHdr),
///   ),
/// );
/// ```
class HdrBadge extends StatelessWidget {
  /// Whether the photo shows in HDR now. Ignored without [onToggle].
  final bool on;

  /// Called on a tap, to switch between HDR and SDR; null when the screen can
  /// only show the photo in SDR.
  final VoidCallback? onToggle;

  /// Why the photo shows in SDR, the tooltip when [onToggle] is null.
  final String? unavailableMessage;

  /// Creates the badge. Pass [onToggle] for the toggle, or
  /// [unavailableMessage] for a photo this screen cannot show in HDR.
  const HdrBadge({
    super.key,
    this.on = true,
    this.onToggle,
    this.unavailableMessage,
  });

  @override
  Widget build(BuildContext context) {
    final onToggle = this.onToggle;
    final lit = onToggle != null && on;
    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.black54,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: lit ? Colors.white70 : Colors.white24),
      ),
      child: Text(
        'HDR',
        style: TextStyle(
          color: lit ? Colors.white : Colors.white54,
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.5,
          decoration: onToggle != null && !on
              ? TextDecoration.lineThrough
              : null,
          decorationColor: Colors.white54,
        ),
      ),
    );
    if (onToggle == null) {
      final message = unavailableMessage;
      return message == null ? chip : Tooltip(message: message, child: chip);
    }
    return Tooltip(
      message: on ? 'Show in SDR' : 'Show in HDR',
      child: Semantics(
        button: true,
        toggled: on,
        label: 'HDR',
        excludeSemantics: true,
        onTap: onToggle,
        child: GestureDetector(
          key: const ValueKey('hdr_badge'),
          behavior: HitTestBehavior.opaque,
          onTap: onToggle,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            // The chip is small to sit over a photo; the area a finger hits
            // around it is the minimum tap target.
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              child: Center(widthFactor: 1, heightFactor: 1, child: chip),
            ),
          ),
        ),
      ),
    );
  }
}
