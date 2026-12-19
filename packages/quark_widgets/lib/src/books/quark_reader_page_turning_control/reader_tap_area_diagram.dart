import 'package:material_ui/material_ui.dart';

import '../../models/reader_tap_layout.dart';
import '../../theme/quark_tokens.dart';
import '../quark_reader_tips.dart';

/// A small drawing of a page in `QuarkReaderPageTurningControl` (#4864),
/// split into the three areas a tap lands in for [tapLayout], each with an
/// arrow or menu icon and a one-word label. The side areas are [edgeFraction]
/// of the width each, as on the page.
///
/// Key prefixes: `reader_tap_diagram` on the drawing and
/// `reader_tap_diagram_<left|center|right>` on each area.
class ReaderTapAreaDiagram extends StatelessWidget {
  /// Creates a drawing of the tap areas for [tapLayout].
  const ReaderTapAreaDiagram({
    required this.tapLayout,
    required this.edgeFraction,
    super.key,
  });

  /// The smallest height of the drawing.
  static const double minHeight = 88;

  /// The layout drawn.
  final ReaderTapLayout tapLayout;

  /// The share of the width each side area takes.
  final double edgeFraction;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    final areas = QuarkReaderTips.areasFor(
      tapLayout: tapLayout,
      backLabel: 'Back',
      menuLabel: 'Menu',
      forwardLabel: 'Next',
    );
    final edgeFlex = (edgeFraction * 100).round();
    return Semantics(
      key: const ValueKey('reader_tap_diagram'),
      container: true,
      label: [
        for (final area in areas)
          '${area.regionLabel ?? area.id}: ${area.label}.',
      ].join(' '),
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(color: tokens.outline),
          borderRadius: BorderRadius.circular(tokens.radiusMd),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: minHeight),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (index, area) in areas.indexed) ...[
                  if (index > 0)
                    VerticalDivider(width: 1, color: tokens.outline),
                  Expanded(
                    flex: area.id == 'center' ? 100 - 2 * edgeFlex : edgeFlex,
                    child: Padding(
                      key: ValueKey('reader_tap_diagram_${area.id}'),
                      padding: EdgeInsets.all(tokens.spacingXs),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        spacing: tokens.spacingXs,
                        children: [
                          if (area.icon case final icon?)
                            Icon(icon, size: 20, color: tokens.foreground),
                          Text(
                            area.label,
                            textAlign: TextAlign.center,
                            style: textTheme.bodySmall?.copyWith(
                              color: tokens.foreground,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
