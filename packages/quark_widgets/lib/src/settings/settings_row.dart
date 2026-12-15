import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';

/// One flat settings row: a `ListTile`, or a `SwitchListTile` from
/// [SettingsRow.toggle], sized to sit inside a hairline-separated section.
///
/// A tap row reports [onTap] and shows a chevron when it leads somewhere.
/// A [destructive] row paints its icon and title in the theme's error color
/// and should not carry a chevron. A switch row shows [value] and reports
/// the flipped value through [onChanged]. Every row keeps at least a 48dp
/// touch target while tightening painted height and spacing.
///
/// Key prefixes: none of its own. The key the caller passes lands on the
/// row, so `tap #settings_open_storage` reaches it.
///
/// ```dart
/// SettingsRow(
///   key: const ValueKey('settings_open_storage'),
///   leading: const Icon(QuarkIcons.storage),
///   title: const Text('Storage devices'),
///   subtitle: const Text('View, mount and rename drives'),
///   chevron: true,
///   onTap: openStorage,
/// );
/// SettingsRow.toggle(
///   title: const Text('Demo mode'),
///   value: demoMode,
///   onChanged: setDemoMode,
/// );
/// ```
class SettingsRow extends StatelessWidget {
  /// Creates a tap row titled [title].
  const SettingsRow({
    required this.title,
    this.leading,
    this.subtitle,
    this.onTap,
    this.chevron = false,
    this.destructive = false,
    super.key,
  }) : value = null,
       onChanged = null;

  /// Creates a switch row titled [title], showing [value].
  const SettingsRow.toggle({
    required this.title,
    required bool this.value,
    this.onChanged,
    this.subtitle,
    super.key,
  }) : leading = null,
       onTap = null,
       chevron = false,
       destructive = false;

  /// What the row is, usually a `Text`.
  final Widget title;

  /// Shown before the title, usually an `Icon`; null shows nothing.
  final Widget? leading;

  /// A line under the title; null shows nothing.
  final Widget? subtitle;

  /// Called when a tap row is tapped. Null leaves the row inert.
  final VoidCallback? onTap;

  /// Whether a tap row ends in a chevron, for a row that opens another page.
  final bool chevron;

  /// Whether the row's icon and title wear the error color, for a row that
  /// deletes or resets.
  final bool destructive;

  /// Whether a switch row's switch is on; null on a tap row.
  final bool? value;

  /// Called with the new value when a switch row is flipped. Null disables
  /// the switch.
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final value = this.value;
    final subtitle = this.subtitle;
    final error = theme.colorScheme.error;

    final styledTitle = DefaultTextStyle.merge(
      style: theme.textTheme.bodyMedium?.copyWith(
        fontWeight: FontWeight.w500,
        color: destructive ? error : null,
      ),
      child: title,
    );
    final styledSubtitle = subtitle == null
        ? null
        : DefaultTextStyle.merge(
            style: theme.textTheme.bodySmall?.copyWith(
              color: tokens.mutedForeground,
            ),
            child: subtitle,
          );

    if (value != null) {
      return SwitchListTile(
        contentPadding: EdgeInsets.zero,
        minTileHeight: kMinInteractiveDimension,
        minVerticalPadding: tokens.spacingSm,
        title: styledTitle,
        subtitle: styledSubtitle,
        value: value,
        onChanged: onChanged,
      );
    }

    return ListTile(
      contentPadding: EdgeInsets.zero,
      minTileHeight: kMinInteractiveDimension,
      minVerticalPadding: tokens.spacingSm,
      horizontalTitleGap: tokens.spacingSm,
      iconColor: destructive ? error : null,
      leading: leading,
      title: styledTitle,
      subtitle: styledSubtitle,
      trailing: chevron
          ? Icon(QuarkIcons.chevron_right, color: tokens.mutedForeground)
          : null,
      onTap: onTap,
    );
  }
}
