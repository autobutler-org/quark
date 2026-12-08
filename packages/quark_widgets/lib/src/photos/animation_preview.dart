import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../layout/quark_bar_icon_button.dart';
import '../theme/quark_tokens.dart';
import '../theme/reduce_motion.dart';

/// The preview of an animation made from photos (#4190): the frames played
/// in order at [frameDelay], forward and back when [bounce], at the
/// animation's shape, with a button that plays and pauses it.
///
/// Each frame comes from [frameBuilder], scaled to cover the frame and
/// centered, which is how the Quark renders it.
///
/// The animation is what is being made, so it plays — except under reduced
/// motion (`reduceMotionOf`), where it starts paused on the first frame and
/// plays only when asked.
///
/// Key prefixes: `animation_preview_play` on the play and pause button.
///
/// ```dart
/// AnimationPreview(
///   frameCount: photos.length,
///   frameDelay: const Duration(milliseconds: 500),
///   bounce: false,
///   aspect: 4 / 3,
///   frameBuilder: (context, index) => Image.memory(bytes[index]),
/// );
/// ```
class AnimationPreview extends StatefulWidget {
  /// Creates the preview.
  const AnimationPreview({
    required this.frameCount,
    required this.frameDelay,
    required this.bounce,
    required this.aspect,
    required this.frameBuilder,
    super.key,
  });

  /// How many photos play.
  final int frameCount;

  /// How long each shows.
  final Duration frameDelay;

  /// Whether the frames play forward and then back, rather than starting
  /// over.
  final bool bounce;

  /// The frame's width over its height.
  final double aspect;

  /// The photo for frame `index`.
  final Widget Function(BuildContext context, int index) frameBuilder;

  /// The frames in the order they play: forward, then back without
  /// repeating the ends when [bounce].
  static List<int> sequence(int frameCount, {required bool bounce}) => [
    for (var i = 0; i < frameCount; i++) i,
    if (bounce)
      for (var i = frameCount - 2; i > 0; i--) i,
  ];

  @override
  State<AnimationPreview> createState() => _AnimationPreviewState();
}

class _AnimationPreviewState extends State<AnimationPreview>
    with WidgetsBindingObserver {
  Timer? _timer;
  int _step = 0;
  bool? _reduceMotion;
  bool _playing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateMotion();
  }

  @override
  void didChangeAccessibilityFeatures() => setState(_updateMotion);

  void _updateMotion() {
    final reduce = reduceMotionOf(context);
    if (reduce == _reduceMotion) return;
    final first = _reduceMotion == null;
    _reduceMotion = reduce;
    if (first) {
      _playing = !reduce;
      _restart();
    } else if (reduce) {
      _playing = false;
      _restart();
    }
  }

  @override
  void didUpdateWidget(AnimationPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.frameDelay != widget.frameDelay ||
        oldWidget.bounce != widget.bounce ||
        oldWidget.frameCount != widget.frameCount) {
      _restart();
    }
  }

  void _restart() {
    _timer?.cancel();
    _timer = null;
    if (!_playing || widget.frameCount < 2) return;
    _timer = Timer.periodic(widget.frameDelay, (_) {
      if (mounted) setState(() => _step++);
    });
  }

  void _toggle() {
    setState(() => _playing = !_playing);
    _restart();
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final order = AnimationPreview.sequence(
      widget.frameCount,
      bounce: widget.bounce,
    );
    final frame = order.isEmpty ? null : order[_step % order.length];
    final playing = _playing;
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: tokens.spacingSm,
      children: [
        Flexible(
          child: AspectRatio(
            aspectRatio: widget.aspect,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(tokens.radiusMd),
              child: ColoredBox(
                color: tokens.input,
                child: frame == null
                    ? null
                    : FittedBox(
                        fit: BoxFit.cover,
                        clipBehavior: Clip.hardEdge,
                        child: widget.frameBuilder(context, frame),
                      ),
              ),
            ),
          ),
        ),
        QuarkBarIconButton(
          key: const ValueKey('animation_preview_play'),
          icon: playing ? QuarkIcons.pause : QuarkIcons.play_arrow,
          tooltip: playing ? 'Pause the preview' : 'Play the preview',
          onPressed: _toggle,
        ),
      ],
    );
  }
}
