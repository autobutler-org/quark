import 'package:material_ui/material_ui.dart';

import '../../models/photo_color_bands.dart';

/// One band of [PhotoHslPanel]'s picker: a round swatch of the band's hue,
/// ringed when [selected], with a dot in its middle when the band [isSet].
///
/// The swatch's color is the band's own hue, the thing it names, so it is
/// worked out from [PhotoColorBand.hue] rather than taken from the theme;
/// the ring and the dot are the theme's.
///
/// Key: `photo_hsl_band_<jsonKey>`, for example `photo_hsl_band_blue`.
class PhotoBandSwatch extends StatelessWidget {
  /// Creates the swatch for [band].
  const PhotoBandSwatch({
    required this.band,
    required this.selected,
    required this.isSet,
    required this.onTap,
    super.key,
  });

  /// The band the swatch picks.
  final PhotoColorBand band;

  /// Whether the band is the one the sliders show.
  final bool selected;

  /// Whether any of the band's sliders is off 0.
  final bool isSet;

  /// Called when the swatch is tapped.
  final VoidCallback onTap;

  /// The swatch's diameter.
  static const size = 36.0;

  /// The side of the square a tap lands in, the 48 dp a finger needs.
  static const target = 48.0;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      label: isSet ? '${band.label}, changed' : band.label,
      onTap: onTap,
      excludeSemantics: true,
      child: Tooltip(
        message: band.label,
        child: InkResponse(
          mouseCursor: WidgetStateMouseCursor.clickable,
          key: ValueKey('photo_hsl_band_${band.jsonKey}'),
          onTap: onTap,
          radius: target / 2,
          child: SizedBox.square(
            dimension: target,
            child: Center(
              child: Container(
                width: size,
                height: size,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: HSVColor.fromAHSV(1, band.hue, 0.75, 0.9).toColor(),
                  border: Border.all(
                    color: selected ? scheme.primary : scheme.outlineVariant,
                    width: selected ? 3 : 1,
                  ),
                ),
                child: isSet
                    ? Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: scheme.surface,
                          border: Border.all(color: scheme.onSurface),
                        ),
                      )
                    : null,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
