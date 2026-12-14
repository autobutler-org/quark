import 'package:material_ui/material_ui.dart';

import '../models/subtitle_appearance.dart';
import '../models/subtitle_cue.dart';

/// The subtitle lines on screen at [position], drawn near the bottom of the
/// area it is given in the viewer's [appearance].
///
/// Lay it over the video, the size of the picture: the text scales with the
/// height it gets. Every cue active at [position] shows, earliest first, so
/// overlapping cues stack. Nothing shows between cues. It never takes a tap,
/// so the player's own gestures still reach the video.
///
/// Key prefixes: `subtitle_overlay_text` on the text while a cue shows.
///
/// ```dart
/// SubtitleOverlay(
///   cues: cues,
///   position: controller.value.position,
///   appearance: const SubtitleAppearance(color: SubtitleColor.yellow),
///   bottomInset: controlsVisible ? 72 : 0,
/// );
/// ```
class SubtitleOverlay extends StatelessWidget {
  /// Creates an overlay showing the [cues] active at [position].
  const SubtitleOverlay({
    required this.cues,
    required this.position,
    this.appearance = const SubtitleAppearance(),
    this.bottomInset = 0,
    super.key,
  });

  /// The track's cues, in any order.
  final List<SubtitleCue> cues;

  /// Where playback is now.
  final Duration position;

  /// The text's size, color and edge.
  final SubtitleAppearance appearance;

  /// Extra room to leave below the text, such as the height of player
  /// controls shown over the bottom of the video.
  final double bottomInset;

  /// The smallest font size, whatever the height: legible in a small inline
  /// player.
  static const double minFontSize = 12;

  /// The largest font size, whatever the height: not a wall of text in a
  /// tall one.
  static const double maxFontSize = 56;

  @override
  Widget build(BuildContext context) {
    final text = cues
        .where((cue) => cue.isActiveAt(position))
        .map((cue) => cue.text)
        .join('\n');
    if (text.isEmpty) return const SizedBox.shrink();
    return IgnorePointer(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final height = constraints.maxHeight.isFinite
              ? constraints.maxHeight
              : MediaQuery.sizeOf(context).height;
          final fontSize = (height * appearance.size.heightFraction).clamp(
            minFontSize,
            maxFontSize,
          );
          final style = TextStyle(
            fontSize: fontSize,
            height: 1.25,
            fontWeight: FontWeight.w600,
            color: appearance.color.color,
          );
          final boxed = appearance.edge == SubtitleEdge.box;
          final label = Text(
            text,
            key: const ValueKey('subtitle_overlay_text'),
            textAlign: TextAlign.center,
            style: style,
          );
          return Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                fontSize,
                0,
                fontSize,
                bottomInset + fontSize * 0.75,
              ),
              child: boxed
                  ? DecoratedBox(
                      decoration: BoxDecoration(
                        color: SubtitleEdge.shade.withValues(alpha: 0.75),
                        borderRadius: BorderRadius.circular(fontSize * 0.2),
                      ),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: fontSize * 0.4,
                          vertical: fontSize * 0.1,
                        ),
                        child: label,
                      ),
                    )
                  : Stack(
                      children: [
                        // The outline: the same text, stroked, under the fill.
                        ExcludeSemantics(
                          child: Text(
                            text,
                            textAlign: TextAlign.center,
                            style: style.copyWith(
                              color: null,
                              foreground: Paint()
                                ..style = PaintingStyle.stroke
                                ..strokeWidth = (fontSize / 8).clamp(2, 5)
                                ..strokeJoin = StrokeJoin.round
                                ..color = SubtitleEdge.shade,
                            ),
                          ),
                        ),
                        label,
                      ],
                    ),
            ),
          );
        },
      ),
    );
  }
}
