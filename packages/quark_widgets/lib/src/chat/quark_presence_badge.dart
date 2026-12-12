import 'package:material_ui/material_ui.dart';

import '../theme/quark_tokens.dart';

/// Marks [child], an avatar or a person glyph, as online in chat (#4636):
/// a small dot in [QuarkTokens.success] at its bottom-end corner, ringed in
/// [QuarkTokens.card] so it reads over any avatar.
///
/// The dot is never the only signal: the badge carries the tooltip and the
/// semantics label "Online", so it works for color-blind users and screen
/// readers. It draws only when the person is online; an offline row shows
/// [child] alone, so callers wrap only an online one.
///
/// Key prefixes: none of its own; the rows that use it key it
/// `member_online_<id>` and `channel_online_<id>`.
///
/// ```dart
/// member.isOnline
///     ? QuarkPresenceBadge(child: avatar)
///     : avatar;
/// ```
class QuarkPresenceBadge extends StatelessWidget {
  /// Draws the online dot over [child].
  const QuarkPresenceBadge({required this.child, this.dotSize = 10, super.key});

  /// The tooltip and semantics label the badge carries.
  static const String label = 'Online';

  /// What the dot sits on, usually an avatar.
  final Widget child;

  /// The dot's diameter, ring included.
  final double dotSize;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: Semantics(
        label: label,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            child,
            PositionedDirectional(
              end: -1,
              bottom: -1,
              child: Container(
                width: dotSize,
                height: dotSize,
                decoration: BoxDecoration(
                  color: tokens.success,
                  shape: BoxShape.circle,
                  border: Border.all(color: tokens.card, width: 1.5),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
