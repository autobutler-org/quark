import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_avatar.dart';
import '../models/settings_hub_item.dart';
import '../theme/quark_tokens.dart';

/// The summary card at the top of a [QuarkSettingsHub]: who is signed in, and
/// one plain line saying how the Quark is doing right now.
///
/// The top row shows the person's avatar, [username], and optional [subtitle]
/// (such as role or Quark name), calling [onTapProfile] when tapped. Below a
/// hairline divider, the status row shows an icon tinted by [healthTone] and
/// [healthLabel], calling [onTapHealth] when tapped (for example to open
/// Health for an admin, or left null for a member).
///
/// Nothing here animates, and every row keeps at least a 48dp touch target
/// when tappable while wrapping cleanly at 200% text scale.
///
/// Key prefixes:
/// - `settings_summary_card` on the card
/// - `settings_summary_profile` on the signed-in person row
/// - `settings_summary_health` on the Quark health row
///
/// ```dart
/// QuarkSettingsSummaryCard(
///   username: 'ada',
///   subtitle: 'Admin · Home',
///   healthLabel: 'Your Quark is working well',
///   healthTone: SettingsHealthTone.good,
///   onTapProfile: () => openSection('account'),
///   onTapHealth: () => openSection('health'),
/// );
/// ```
class QuarkSettingsSummaryCard extends StatelessWidget {
  /// Creates a summary card for [username] and [healthLabel].
  const QuarkSettingsSummaryCard({
    required this.username,
    required this.healthLabel,
    this.healthTone = SettingsHealthTone.neutral,
    this.subtitle,
    this.avatar,
    this.avatarId,
    this.onTapProfile,
    this.onTapHealth,
    super.key,
  });

  /// The signed-in person's display name or username.
  final String username;

  /// One line describing how the Quark is doing, such as "Your Quark is
  /// working well".
  final String healthLabel;

  /// Picks the status icon and token color for [healthLabel].
  final SettingsHealthTone healthTone;

  /// Optional secondary line under [username], such as role or Quark name.
  final String? subtitle;

  /// Optional custom avatar widget (such as a network-backed profile picture).
  /// When null, renders a [QuarkAvatar] from [avatarId] or [username].
  final Widget? avatar;

  /// Stable id passed to the fallback [QuarkAvatar] when [avatar] is null.
  final String? avatarId;

  /// Called when the person row is tapped. Null leaves the row non-interactive.
  final VoidCallback? onTapProfile;

  /// Called when the health row is tapped. Null leaves the row non-interactive.
  final VoidCallback? onTapHealth;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    final (healthIcon, healthColor) = switch (healthTone) {
      SettingsHealthTone.good => (
        QuarkIcons.check_circle_outline,
        tokens.success,
      ),
      SettingsHealthTone.warning => (QuarkIcons.warning_amber, tokens.warning),
      SettingsHealthTone.error => (QuarkIcons.error_outline, tokens.error),
      SettingsHealthTone.neutral => (
        QuarkIcons.info_outline,
        tokens.mutedForeground,
      ),
    };

    return Material(
      key: const ValueKey('settings_summary_card'),
      color: tokens.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(tokens.radiusLg),
        side: BorderSide(color: tokens.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            mouseCursor: WidgetStateMouseCursor.clickable,
            key: const ValueKey('settings_summary_profile'),
            onTap: onTapProfile,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: kMinInteractiveDimension,
              ),
              child: Padding(
                padding: EdgeInsets.all(tokens.spacingMd),
                child: Row(
                  children: [
                    avatar ??
                        QuarkAvatar(
                          id: avatarId ?? username,
                          name: username,
                          size: 40,
                        ),
                    SizedBox(width: tokens.spacingSm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            username,
                            style: textTheme.titleMedium?.copyWith(
                              color: tokens.cardForeground,
                            ),
                          ),
                          if (subtitle != null && subtitle!.isNotEmpty)
                            Text(
                              subtitle!,
                              style: textTheme.bodySmall?.copyWith(
                                color: tokens.mutedForeground,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (onTapProfile != null)
                      Icon(
                        QuarkIcons.chevron_right,
                        color: tokens.mutedForeground,
                      ),
                  ],
                ),
              ),
            ),
          ),
          Divider(height: 1, color: tokens.border),
          InkWell(
            mouseCursor: WidgetStateMouseCursor.clickable,
            key: const ValueKey('settings_summary_health'),
            onTap: onTapHealth,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: kMinInteractiveDimension,
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: tokens.spacingMd,
                  vertical: tokens.spacingSm,
                ),
                child: Row(
                  children: [
                    Icon(healthIcon, size: 20, color: healthColor),
                    SizedBox(width: tokens.spacingSm),
                    Expanded(
                      child: Text(
                        healthLabel,
                        style: textTheme.bodyMedium?.copyWith(
                          color: tokens.cardForeground,
                        ),
                      ),
                    ),
                    if (onTapHealth != null)
                      Icon(
                        QuarkIcons.chevron_right,
                        color: tokens.mutedForeground,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
