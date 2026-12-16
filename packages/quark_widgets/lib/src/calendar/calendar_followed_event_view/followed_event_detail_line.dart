import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// One detail of a followed event's read view: a muted glyph and its text,
/// wrapping under itself.
class FollowedEventDetailLine extends StatelessWidget {
  /// Creates the line showing [text] after [icon].
  const FollowedEventDetailLine({
    required this.icon,
    required this.text,
    super.key,
  });

  /// The glyph saying what the line is.
  final IconData icon;

  /// What the line says.
  final String text;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Padding(
      padding: EdgeInsets.only(top: tokens.spacingSm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: tokens.mutedForeground),
          SizedBox(width: tokens.spacingSm),
          Expanded(child: Text(text)),
        ],
      ),
    );
  }
}
