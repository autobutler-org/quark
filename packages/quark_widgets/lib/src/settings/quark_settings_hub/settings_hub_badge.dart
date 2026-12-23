import 'package:material_ui/material_ui.dart';

import '../../core/quark_tint_badge.dart';
import '../../models/settings_hub_item.dart';
import '../../theme/quark_tokens.dart';

/// A compact count badge on a [SettingsHubRow].
///
/// Unselected rows draw a [QuarkTintBadge] in [QuarkTokens.primary] or
/// [QuarkTokens.warning], matching the app's WCAG-checked badge treatment.
/// Selected sidebar rows invert to [QuarkTokens.primaryForeground] so the
/// count stays legible on the [QuarkTokens.primary] fill.
///
/// Key prefixes: `settings_hub_badge_<itemId>` on the badge.
class SettingsHubBadge extends StatelessWidget {
  /// Creates a count badge for section [itemId] displaying [count].
  const SettingsHubBadge({
    required this.itemId,
    required this.count,
    this.tone = SettingsHubBadgeTone.accent,
    this.selected = false,
    this.semanticLabel,
    super.key,
  });

  /// The section id, used to build the deterministic key.
  final String itemId;

  /// The count to display; counts above 99 render as `99+`.
  final int count;

  /// The badge's color role when not [selected].
  final SettingsHubBadgeTone tone;

  /// Whether the enclosing row is filled with [QuarkTokens.primary].
  final bool selected;

  /// Optional screen-reader description replacing the bare number.
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final label = count > 99 ? '99+' : '$count';
    final badgeKey = ValueKey('settings_hub_badge_$itemId');

    if (selected) {
      final pill = DecoratedBox(
        key: badgeKey,
        decoration: BoxDecoration(
          color: tokens.primaryForeground,
          borderRadius: BorderRadius.circular(tokens.radiusSm),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: tokens.spacingXs),
          child: Text(
            label,
            maxLines: 1,
            style: TextStyle(
              color: tokens.primary,
              fontSize: 11,
              fontWeight: FontWeight.w600,
              height: 1.3,
            ),
          ),
        ),
      );
      return semanticLabel == null
          ? pill
          : Semantics(label: semanticLabel, child: pill);
    }

    final color = switch (tone) {
      SettingsHubBadgeTone.accent => tokens.primary,
      SettingsHubBadgeTone.warning => tokens.warning,
    };
    return QuarkTintBadge(
      key: badgeKey,
      label: label,
      color: color,
      semanticLabel: semanticLabel,
      dense: true,
    );
  }
}
