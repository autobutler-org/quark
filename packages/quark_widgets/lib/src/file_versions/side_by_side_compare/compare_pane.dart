import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// One side of a `SideBySideCompare`: [label] above [child], which fills the
/// rest of the pane inside a bordered, clipped frame.
class ComparePane extends StatelessWidget {
  /// Creates the pane showing [child] under [label].
  const ComparePane({required this.label, required this.child, super.key});

  /// What this side is.
  final String label;

  /// What this side shows.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final radius = BorderRadius.circular(tokens.radiusSm);
    return Padding(
      padding: EdgeInsets.all(tokens.spacingSm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(
              context,
            ).textTheme.titleSmall?.copyWith(color: tokens.secondaryForeground),
          ),
          SizedBox(height: tokens.spacingXs),
          Expanded(
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(color: tokens.border),
                borderRadius: radius,
              ),
              child: ClipRRect(
                borderRadius: radius,
                child: SizedBox.expand(child: child),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
