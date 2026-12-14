import 'package:material_ui/material_ui.dart';

import 'side_by_side_compare/compare_pane.dart';

/// Two things shown next to each other to compare, each under its label:
/// [before] on the left and [after] on the right, or stacked [before] above
/// [after] below [breakpoint] wide, where two columns would be too narrow to
/// see anything.
///
/// The caller supplies both sides as widgets, so the view needs no network
/// and no decoder: an image, a rendered SVG, a placeholder. Each side gets
/// half the space and is clipped to it. Give the view bounded size, such as a
/// `Scaffold` body.
///
/// Key prefixes: `side_by_side_compare` on the view, `side_by_side_before`
/// and `side_by_side_after` on the two panes.
///
/// ```dart
/// SideBySideCompare(
///   beforeLabel: 'Oct 9, 2026, 8:00 AM',
///   afterLabel: 'Now',
///   before: Image.memory(oldBytes, fit: BoxFit.contain),
///   after: Image.memory(newBytes, fit: BoxFit.contain),
/// )
/// ```
class SideBySideCompare extends StatelessWidget {
  /// Creates the view over [before] and [after].
  const SideBySideCompare({
    required this.before,
    required this.after,
    required this.beforeLabel,
    required this.afterLabel,
    super.key,
  });

  /// The width below which the panes stack instead of sitting side by side.
  static const double breakpoint = 600;

  /// The older side.
  final Widget before;

  /// The newer side.
  final Widget after;

  /// What the older side is, such as when that version was saved.
  final String beforeLabel;

  /// What the newer side is, such as "Now".
  final String afterLabel;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      key: const ValueKey('side_by_side_compare'),
      builder: (context, constraints) {
        final panes = [
          Expanded(
            key: const ValueKey('side_by_side_before'),
            child: ComparePane(label: beforeLabel, child: before),
          ),
          Expanded(
            key: const ValueKey('side_by_side_after'),
            child: ComparePane(label: afterLabel, child: after),
          ),
        ];
        return constraints.maxWidth < breakpoint
            ? Column(children: panes)
            : Row(children: panes);
      },
    );
  }
}
