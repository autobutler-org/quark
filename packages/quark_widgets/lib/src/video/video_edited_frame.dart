import 'package:material_ui/material_ui.dart';

import '../models/video_edit.dart';

/// Renders a video surface with non-destructive [VideoPlaybackEdits] applied:
/// quarter-turn rotation, horizontal/vertical flip, normalized crop framing,
/// and GPU color filter matrix (#4210).
///
/// When [showOriginal] is true, every transform and filter is bypassed so the
/// user can compare before and after instantly. Setting [applyCrop] to false
/// keeps the full oriented frame visible while editing the crop box with
/// [VideoCropOverlay].
///
/// Key prefixes: `video_edited_frame`.
///
/// ```dart
/// VideoEditedFrame(
///   aspectRatio: 16 / 9,
///   edits: const VideoPlaybackEdits(
///     color: VideoColorValues(exposure: 0.2, warmth: 0.15),
///   ),
///   child: const ColoredBox(color: Colors.black),
/// );
/// ```
class VideoEditedFrame extends StatelessWidget {
  /// Wraps [child] (whose natural aspect ratio is [aspectRatio]) with [edits].
  const VideoEditedFrame({
    required this.aspectRatio,
    required this.child,
    this.edits = VideoPlaybackEdits.none,
    this.showOriginal = false,
    this.applyCrop = true,
    this.overlay,
    super.key,
  });

  /// Natural width/height ratio of [child] before [edits].
  final double aspectRatio;

  /// The video texture widget.
  final Widget child;

  /// Edits to apply during display.
  final VideoPlaybackEdits edits;

  /// Bypasses all edits for instant before/after comparison.
  final bool showOriginal;

  /// Applies [VideoPlaybackEdits.crop] when true. Set to false while drawing
  /// an interactive crop overlay over the uncropped frame.
  final bool applyCrop;

  /// Optional overlay layered over the oriented frame (for example a
  /// [VideoCropOverlay] when [applyCrop] is false).
  final Widget? overlay;

  @override
  Widget build(BuildContext context) {
    final safeRatio = aspectRatio.isFinite && aspectRatio > 0
        ? aspectRatio
        : 16 / 9;

    if (showOriginal) {
      return AspectRatio(
        key: const ValueKey('video_edited_frame'),
        aspectRatio: safeRatio,
        child: overlay == null
            ? child
            : Stack(fit: StackFit.expand, children: [child, overlay!]),
      );
    }

    final quarterTurns = (((edits.rotation % 360) + 360) % 360) ~/ 90;
    final orientedRatio = quarterTurns.isOdd ? 1 / safeRatio : safeRatio;

    Widget visual = child;
    if (!edits.color.isIdentity) {
      visual = ColorFiltered(
        colorFilter: ColorFilter.matrix(edits.color.toColorFilterMatrix()),
        child: visual,
      );
    }

    Widget oriented = RotatedBox(
      quarterTurns: quarterTurns,
      child: AspectRatio(aspectRatio: safeRatio, child: visual),
    );

    if (edits.flipHorizontal || edits.flipVertical) {
      oriented = Transform.flip(
        flipX: edits.flipHorizontal,
        flipY: edits.flipVertical,
        child: oriented,
      );
    }

    final crop = edits.crop;
    if (!applyCrop || crop.isFull) {
      return AspectRatio(
        key: const ValueKey('video_edited_frame'),
        aspectRatio: orientedRatio,
        child: overlay == null
            ? oriented
            : Stack(fit: StackFit.expand, children: [oriented, overlay!]),
      );
    }

    final croppedRatio = orientedRatio * (crop.width / crop.height);
    return AspectRatio(
      key: const ValueKey('video_edited_frame'),
      aspectRatio: croppedRatio,
      child: ClipRect(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final fullWidth = constraints.maxWidth / crop.width;
            final fullHeight = constraints.maxHeight / crop.height;
            return Stack(
              clipBehavior: Clip.hardEdge,
              children: [
                Positioned(
                  left: -crop.left * fullWidth,
                  top: -crop.top * fullHeight,
                  width: fullWidth,
                  height: fullHeight,
                  child: oriented,
                ),
                if (overlay != null) Positioned.fill(child: overlay!),
              ],
            );
          },
        ),
      ),
    );
  }
}
