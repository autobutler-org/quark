import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/panorama_kind.dart';

/// The chip that marks a panorama ("PANO") or a 360 photo ("360°").
///
/// Left without [onViewFlatChanged] it is the compact chip a thumbnail corner
/// wants, text only. Given one it is the viewer's control: the chip with a
/// button beside it that switches between looking around and the plain image.
/// The button reads "View flat" while the photo is shown as a panorama or a
/// sphere, and "Look around" once [viewFlat] shows it flat.
///
/// Its colors are fixed rather than themed, as `LiveBadge`'s are: it is drawn
/// on top of a photograph, not on a surface.
///
/// Key prefixes: `panorama_badge_view_flat` on the toggle button, only
/// rendered with [onViewFlatChanged].
///
/// ```dart
/// PanoramaBadge(
///   kind: PanoramaKind.sphere,
///   viewFlat: viewFlat,
///   onViewFlatChanged: (flat) => setState(() => viewFlat = flat),
/// );
/// ```
class PanoramaBadge extends StatelessWidget {
  /// Creates the badge for a photo of [kind].
  const PanoramaBadge({
    required this.kind,
    this.viewFlat = false,
    this.onViewFlatChanged,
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

  @override
  Widget build(BuildContext context) {
    final label = switch (kind) {
      PanoramaKind.panorama => 'PANO',
      PanoramaKind.sphere => '360°',
    };
    final onViewFlatChanged = this.onViewFlatChanged;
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
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        chip,
        TextButton.icon(
          key: const ValueKey('panorama_badge_view_flat'),
          onPressed: () => onViewFlatChanged(!viewFlat),
          style: TextButton.styleFrom(
            foregroundColor: Colors.white,
            backgroundColor: Colors.black54,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(6),
              side: const BorderSide(color: Colors.white24),
            ),
          ),
          icon: Icon(viewFlat ? lookIcon : QuarkIcons.image_outlined, size: 16),
          label: Text(viewFlat ? 'Look around' : 'View flat'),
        ),
      ],
    );
  }
}
