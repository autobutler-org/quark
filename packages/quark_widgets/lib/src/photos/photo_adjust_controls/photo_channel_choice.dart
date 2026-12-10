import 'package:material_ui/material_ui.dart';

import '../../core/quark_segmented_choice.dart';
import '../../models/photo_adjustments.dart';
import '../../models/photo_tone_channels.dart';

/// The channel picker of a levels or curves panel in [PhotoAdjustControls]:
/// RGB, Red, Green or Blue.
///
/// Key prefix: `photo_adjust_channel_<group>_<channel>` on each segment's
/// label, for example `photo_adjust_channel_curves_red`.
class PhotoChannelChoice extends StatelessWidget {
  /// Creates the picker for [group] with [channel] picked.
  const PhotoChannelChoice({
    required this.group,
    required this.channel,
    required this.onChanged,
    super.key,
  });

  /// The panel the picker sits in, which names its keys.
  final PhotoAdjustmentGroup group;

  /// The channel picked.
  final PhotoChannel channel;

  /// Called with the channel tapped.
  final ValueChanged<PhotoChannel> onChanged;

  @override
  Widget build(BuildContext context) {
    return QuarkSegmentedChoice<PhotoChannel>(
      segments: [
        for (final c in PhotoChannel.values)
          ButtonSegment(
            value: c,
            label: Text(
              c.label,
              key: ValueKey('photo_adjust_channel_${group.name}_${c.jsonKey}'),
            ),
          ),
      ],
      selected: channel,
      onChanged: onChanged,
    );
  }
}
