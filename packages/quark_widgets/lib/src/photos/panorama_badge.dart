import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/panorama_kind.dart';

/// The chip that marks a panorama ("PANO") or a 360 photo ("360°").
///
/// Left without [onViewFlatChanged] it is the compact chip a thumbnail corner
/// wants, text only. Given one it is the viewer's control: the chip with a
/// button beside it that switches between looking around and the plain image.
/// The button reads "View flat" while the photo is shown as a panorama or a
/// sphere, and "Look around" once [viewFlat] shows it flat. When
/// [onMotionLookChanged] is also provided and [viewFlat] is false, a second
/// pill toggles moving the phone to look around.
///
/// Its colors are fixed rather than themed, as `LiveBadge`'s are: it is drawn
/// on top of a photograph, not on a surface.
///
/// Key prefixes: `panorama_badge_view_flat` on the flat toggle button (only
/// rendered with [onViewFlatChanged]), and `panorama_badge_motion_look` on the
/// motion-look toggle (only rendered with [onMotionLookChanged] while
/// [viewFlat] is false).
///
/// ```dart
/// PanoramaBadge(
///   kind: PanoramaKind.sphere,
///   viewFlat: viewFlat,
///   onViewFlatChanged: (flat) => setState(() => viewFlat = flat),
///   motionLook: motionLook,
///   onMotionLookChanged: (on) => setState(() => motionLook = on),
/// );
/// ```
class PanoramaBadge extends StatelessWidget {
  /// Creates the badge for a photo of [kind].
  const PanoramaBadge({
    required this.kind,
    this.viewFlat = false,
    this.onViewFlatChanged,
    this.motionLook = false,
    this.onMotionLookChanged,
    super.key,
  });

  /// Whether the photo is a panorama or a 360 photo, which picks the label.
  final PanoramaKind kind;

  /// Whether the viewer shows the plain image. Ignored without
  /// [onViewFlatChanged].
  final bool viewFlat;

  /// Called with the flat state the user asked for. Null draws the compact
  /// chip with no button.
  final ValueChanged<bool>? onViewFlatChanged;

  /// Whether moving the phone to look around is currently active. Ignored
  /// without [onMotionLookChanged] or while [viewFlat] is true.
  final bool motionLook;

  /// Called when the user toggles moving the phone to look around. Null hides
  /// the control (for web, desktop, and devices without a gyroscope).
  final ValueChanged<bool>? onMotionLookChanged;

  @override
  Widget build(BuildContext context) {
    final label = switch (kind) {
      PanoramaKind.panorama => 'PANO',
      PanoramaKind.sphere => '360°',
    };
    final onViewFlatChanged = this.onViewFlatChanged;
    final onMotionLookChanged = this.onMotionLookChanged;
    final compact = onViewFlatChanged == null;
    final chip = Container(
      padding: compact
          ? const EdgeInsets.symmetric(horizontal: 4, vertical: 2)
          : const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.black54,
        borderRadius: BorderRadius.circular(compact ? 3 : 6),
        border: compact ? null : Border.all(color: Colors.white24),
      ),
      child: Text(
        label,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.3,
        ),
      ),
    );
    if (compact) return chip;
    final lookIcon = kind == PanoramaKind.sphere
        ? QuarkIcons.threesixty
        : QuarkIcons.panorama;
    ButtonStyle pillStyle({bool active = false}) => TextButton.styleFrom(
      foregroundColor: active ? Colors.black : Colors.white,
      backgroundColor: active ? Colors.white : Colors.black54,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(6),
        side: BorderSide(color: active ? Colors.white : Colors.white24),
      ),
    );
    return Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 6,
      runSpacing: 6,
      children: [
        chip,
        if (onMotionLookChanged != null && !viewFlat)
          Tooltip(
            message: 'Move phone to look around',
            child: TextButton.icon(
              key: const ValueKey('panorama_badge_motion_look'),
              onPressed: () => onMotionLookChanged(!motionLook),
              style: pillStyle(active: motionLook),
              icon: const Icon(QuarkIcons.smartphone, size: 16),
              label: Semantics(
                toggled: motionLook,
                child: const Text('Move phone'),
              ),
            ),
          ),
        TextButton.icon(
          key: const ValueKey('panorama_badge_view_flat'),
          onPressed: () => onViewFlatChanged(!viewFlat),
          style: pillStyle(),
          icon: Icon(viewFlat ? lookIcon : QuarkIcons.image_outlined, size: 16),
          label: Text(viewFlat ? 'Look around' : 'View flat'),
        ),
      ],
    );
  }
}
