import 'package:material_ui/material_ui.dart';

import '../core/quark_segmented_choice.dart';
import '../theme/quark_tokens.dart';

/// The settings of an animation made from photos (#4190): the order the
/// photos play in, how long each shows, and whether it loops or bounces.
///
/// The frames are a strip that scrolls with a drag and reorders with a
/// long press and a drag; [onReorder] reports the
/// frame moved and the place it now has. Every value is the caller's.
///
/// Key prefixes: `animation_frame_<index>` on each frame,
/// `animation_speed` on the speed slider, and `animation_mode_loop` and
/// `animation_mode_bounce` on the two modes.
///
/// ```dart
/// AnimationControls(
///   frameCount: photos.length,
///   frameBuilder: (context, index) => thumbnail(photos[index]),
///   onReorder: controller.reorder,
///   frameDelay: controller.frameDelay,
///   onFrameDelayChanged: controller.setFrameDelay,
///   bounce: controller.bounce,
///   onBounceChanged: controller.setBounce,
/// );
/// ```
class AnimationControls extends StatelessWidget {
  /// Creates the controls.
  const AnimationControls({
    required this.frameCount,
    required this.frameBuilder,
    required this.onReorder,
    required this.frameDelay,
    required this.onFrameDelayChanged,
    required this.bounce,
    required this.onBounceChanged,
    super.key,
  });

  /// The shortest time a photo shows.
  static const Duration minFrameDelay = Duration(milliseconds: 100);

  /// The longest time a photo shows.
  static const Duration maxFrameDelay = Duration(seconds: 2);

  /// How many photos play.
  final int frameCount;

  /// A thumbnail of frame `index`, cropped square.
  final Widget Function(BuildContext context, int index) frameBuilder;

  /// Called when a frame is dragged to a new place: its old index, and its
  /// index once moved.
  final void Function(int oldIndex, int newIndex) onReorder;

  /// How long each photo shows, [minFrameDelay] to [maxFrameDelay].
  final Duration frameDelay;

  /// Called as the speed slider moves, in steps of 50 ms.
  final ValueChanged<Duration> onFrameDelayChanged;

  /// Whether the photos play forward and then back.
  final bool bounce;

  /// Called with the mode tapped.
  final ValueChanged<bool> onBounceChanged;

  static String _seconds(int ms) =>
      (ms / 1000).toStringAsFixed(ms % 100 == 0 ? 1 : 2);

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final labelStyle = Theme.of(context).textTheme.labelLarge;
    final ms = frameDelay.inMilliseconds.clamp(
      minFrameDelay.inMilliseconds,
      maxFrameDelay.inMilliseconds,
    );
    final seconds = _seconds(ms);
    return Padding(
      padding: EdgeInsets.all(tokens.spacingMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        spacing: tokens.spacingSm,
        children: [
          Text('Order — hold and drag to rearrange', style: labelStyle),
          SizedBox(
            height: 72,
            child: ReorderableListView.builder(
              scrollDirection: Axis.horizontal,
              buildDefaultDragHandles: false,
              itemCount: frameCount,
              onReorderItem: onReorder,
              itemBuilder: (context, index) =>
                  ReorderableDelayedDragStartListener(
                    key: ValueKey('animation_frame_$index'),
                    index: index,
                    child: Tooltip(
                      message: 'Photo ${index + 1}, hold and drag to move',
                      child: Padding(
                        padding: EdgeInsets.only(right: tokens.spacingXs),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(tokens.radiusSm),
                          child: SizedBox.square(
                            dimension: 72,
                            child: frameBuilder(context, index),
                          ),
                        ),
                      ),
                    ),
                  ),
            ),
          ),
          Text('Speed: $seconds s per photo', style: labelStyle),
          Tooltip(
            message: 'How long each photo shows',
            child: Slider(
              key: const ValueKey('animation_speed'),
              value: ms.toDouble(),
              min: minFrameDelay.inMilliseconds.toDouble(),
              max: maxFrameDelay.inMilliseconds.toDouble(),
              divisions:
                  (maxFrameDelay.inMilliseconds -
                      minFrameDelay.inMilliseconds) ~/
                  50,
              label: '$seconds s',
              semanticFormatterCallback: (value) =>
                  'Speed ${_seconds(value.round())} seconds per photo',
              onChanged: (value) =>
                  onFrameDelayChanged(Duration(milliseconds: value.round())),
            ),
          ),
          QuarkSegmentedChoice<bool>(
            segments: const [
              ButtonSegment(
                value: false,
                tooltip: 'Start over after the last photo',
                label: Text('Loop', key: ValueKey('animation_mode_loop')),
              ),
              ButtonSegment(
                value: true,
                tooltip: 'Play forward, then back',
                label: Text('Bounce', key: ValueKey('animation_mode_bounce')),
              ),
            ],
            selected: bounce,
            onChanged: onBounceChanged,
          ),
        ],
      ),
    );
  }
}
