import 'package:material_ui/material_ui.dart';

import '../core/quark_segmented_choice.dart';
import '../models/photo_geometry.dart';
import '../models/photo_geometry_tool.dart';
import '../theme/quark_tokens.dart';
import 'photo_geometry_controls/photo_geometry_slider.dart';

/// The controls of the photo geometry editor (#4206): a choice of tool and
/// that tool's settings, and the crop to the clean rectangle under them.
///
/// - **Perspective**: the vertical and horizontal keystone sliders. Moving
///   one while four corners are set goes back to the sliders.
/// - **Corners**: how to place the corners on the photo, and a button that
///   puts them back.
/// - **Lens**: distortion and vignetting, by hand.
///
/// The edit and the tool are the caller's: [geometry] and [tool] in,
/// [onChanged] and [onToolChanged] out.
///
/// Key prefixes: `photo_geometry_tool_<tool>` on each tool's label,
/// `photo_geometry_<vertical|horizontal|distortion|vignette>` on the
/// sliders, `photo_geometry_reset_corners`, and `photo_geometry_crop`.
///
/// ```dart
/// PhotoGeometryControls(
///   geometry: controller.geometry,
///   tool: controller.tool,
///   onToolChanged: controller.setTool,
///   onChanged: controller.setGeometry,
/// );
/// ```
class PhotoGeometryControls extends StatelessWidget {
  /// Creates the controls.
  const PhotoGeometryControls({
    required this.geometry,
    required this.tool,
    required this.onToolChanged,
    required this.onChanged,
    super.key,
  });

  /// The edit the controls show.
  final PhotoGeometry geometry;

  /// The tool showing.
  final PhotoGeometryTool tool;

  /// Called with the tool picked.
  final ValueChanged<PhotoGeometryTool> onToolChanged;

  /// Called with the edit as a control changes it.
  final ValueChanged<PhotoGeometry> onChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final muted = Theme.of(
      context,
    ).textTheme.bodyMedium?.copyWith(color: tokens.mutedForeground);
    final cornersSet = geometry.corners != null;
    final gap = SizedBox(height: tokens.spacingMd);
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
              QuarkSegmentedChoice<PhotoGeometryTool>(
                segments: [
                  for (final t in PhotoGeometryTool.values)
                    ButtonSegment(
                      value: t,
                      label: Text(
                        t.label,
                        key: ValueKey('photo_geometry_tool_${t.name}'),
                      ),
                    ),
                ],
                selected: tool,
                onChanged: onToolChanged,
              ),
              gap,
              ...switch (tool) {
                PhotoGeometryTool.perspective => [
                  if (cornersSet) ...[
                    Text(
                      'Four corners are set. Moving a slider starts over '
                      'from the sliders.',
                      style: muted,
                    ),
                    gap,
                  ],
                  PhotoGeometrySlider(
                    id: 'vertical',
                    label: 'Vertical',
                    caption:
                        'Right widens the top, for a building that '
                        'leans back.',
                    value: cornersSet ? 0 : geometry.vertical,
                    onChanged: (v) => onChanged(
                      geometry.copyWith(
                        vertical: v,
                        horizontal: cornersSet ? 0 : null,
                        clearCorners: true,
                      ),
                    ),
                  ),
                  gap,
                  PhotoGeometrySlider(
                    id: 'horizontal',
                    label: 'Horizontal',
                    caption: 'Right makes the right side taller.',
                    value: cornersSet ? 0 : geometry.horizontal,
                    onChanged: (v) => onChanged(
                      geometry.copyWith(
                        vertical: cornersSet ? 0 : null,
                        horizontal: v,
                        clearCorners: true,
                      ),
                    ),
                  ),
                ],
                PhotoGeometryTool.corners => [
                  Text(
                    'Drag the corners onto lines that should be straight, '
                    'such as the edges of a wall or a sign.',
                    style: muted,
                  ),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton(
                      key: const ValueKey('photo_geometry_reset_corners'),
                      onPressed:
                          cornersSet ||
                              geometry.vertical != 0 ||
                              geometry.horizontal != 0
                          ? () => onChanged(
                              geometry.copyWith(
                                vertical: 0,
                                horizontal: 0,
                                clearCorners: true,
                              ),
                            )
                          : null,
                      child: const Text('Reset corners'),
                    ),
                  ),
                ],
                PhotoGeometryTool.lens => [
                  PhotoGeometrySlider(
                    id: 'distortion',
                    label: 'Distortion',
                    caption:
                        'Right straightens lines that bulge out, left '
                        'lines that pinch in.',
                    value: geometry.distortion,
                    onChanged: (v) =>
                        onChanged(geometry.copyWith(distortion: v)),
                  ),
                  gap,
                  PhotoGeometrySlider(
                    id: 'vignette',
                    label: 'Dark corners',
                    caption: 'Right brightens corners the lens left dark.',
                    value: geometry.vignette,
                    onChanged: (v) => onChanged(geometry.copyWith(vignette: v)),
                  ),
                ],
              },
              SwitchListTile(
                key: const ValueKey('photo_geometry_crop'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Crop empty edges'),
                value: geometry.cropToClean,
                onChanged: (v) => onChanged(geometry.copyWith(cropToClean: v)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
