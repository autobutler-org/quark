import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// The height of a group heading in a menu, shorter than a row since it
/// takes no taps.
const double quarkMenuHeaderHeight = 32;

/// The small heading over a group of menu rows, such as "Save" over the
/// downloads, drawn for a `QuarkMenuEntry.header`.
///
/// It reads in the muted color at the label size and is announced as a
/// header, so a long menu can be scanned by group instead of row by row.
class QuarkMenuHeader extends StatelessWidget {
  /// Creates the heading reading [label].
  const QuarkMenuHeader({required this.label, super.key});

  /// The group's name.
  final String label;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Semantics(
      header: true,
      child: Align(
        alignment: AlignmentDirectional.bottomStart,
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            color: tokens.secondaryForeground,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.4,
          ),
        ),
      ),
    );
  }
}
