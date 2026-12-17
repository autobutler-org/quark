import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// One detail row of `CalendarEventDetails`: a leading glyph paired with a
/// wrapping [child] in readable spacing.
class EventDetailsLine extends StatelessWidget {
  /// Creates a detail row with [icon] beside [child].
  const EventDetailsLine({required this.icon, required this.child, super.key});

  /// The glyph naming what the row shows.
  final IconData icon;

  /// The content beside [icon].
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(icon, size: 20, color: tokens.mutedForeground),
        ),
        SizedBox(width: tokens.spacingMd),
        Expanded(child: child),
      ],
    );
  }
}
