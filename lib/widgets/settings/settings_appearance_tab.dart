import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Appearance section of Settings (#5170): theme mode (System, Light,
/// Dark), high contrast (#2601), left-handed mode (#1812), the user's own
/// theme color (#2740), and, for an admin, the Quark's default theme color.
class SettingsAppearanceTab extends StatelessWidget {
  /// Creates the Appearance section.
  const SettingsAppearanceTab({
    required this.theme,
    required this.onThemeChanged,
    this.highContrast = false,
    this.onHighContrastChanged,
    this.leftHanded = false,
    this.onLeftHandedChanged,
    required this.themeColor,
    required this.followsQuarkThemeColor,
    required this.quarkThemeColor,
    this.onThemeColorChanged,
    this.onQuarkThemeColorChanged,
    this.header,
    super.key,
  });

  /// The selected theme mode.
  final ThemeMode theme;

  /// Called with the theme mode the user picked.
  final ValueChanged<ThemeMode> onThemeChanged;

  /// Whether the high-contrast themes are switched on.
  final bool highContrast;

  /// Called when the user flips high contrast. Null hides the switch.
  final ValueChanged<bool>? onHighContrastChanged;

  /// Whether navigation controls are mirrored for the left hand.
  final bool leftHanded;

  /// Called when the user flips left-handed mode. Null hides the switch.
  final ValueChanged<bool>? onLeftHandedChanged;

  /// The theme color the app wears: the user's own, or the Quark's while
  /// [followsQuarkThemeColor].
  final QuarkThemeColor themeColor;

  /// Whether the user follows the Quark's default theme color rather than one
  /// of their own.
  final bool followsQuarkThemeColor;

  /// The Quark's default theme color, which an admin sets.
  final QuarkThemeColor quarkThemeColor;

  /// Called with the storage string of the theme color the user picked for
  /// themselves, empty to follow the Quark's. Null hides the section, as when
  /// nobody is signed in.
  final ValueChanged<String>? onThemeColorChanged;

  /// Called with the storage string of the theme color an admin picked as the
  /// Quark's default. Null hides the section, as for a non-admin.
  final ValueChanged<String>? onQuarkThemeColorChanged;

  /// Shown above the section's content and scrolled with it, such as the
  /// page's disconnected banner; null shows nothing.
  final Widget? header;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final tokens = QuarkTokens.of(context);
    final onThemeColorChanged = this.onThemeColorChanged;
    final onQuarkThemeColorChanged = this.onQuarkThemeColorChanged;
    final sectionGap = SizedBox(height: tokens.spacingMd);

    return ListView(
      padding: EdgeInsets.all(tokens.spacingMd),
      children: [
        if (header != null) ...[header!, sectionGap],
        QuarkSection(
          title: 'Theme',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              RadioGroup<ThemeMode>(
                groupValue: theme,
                onChanged: (v) {
                  if (v != null) onThemeChanged(v);
                },
                child: Column(
                  children: [
                    for (final (label, value) in const [
                      ('System', ThemeMode.system),
                      ('Light', ThemeMode.light),
                      ('Dark', ThemeMode.dark),
                    ])
                      RadioListTile<ThemeMode>(
                        contentPadding: EdgeInsets.zero,
                        minTileHeight: kMinInteractiveDimension,
                        minVerticalPadding: tokens.spacingSm,
                        horizontalTitleGap: tokens.spacingSm,
                        title: Text(label, style: textTheme.bodyMedium),
                        value: value,
                      ),
                  ],
                ),
              ),
              if (onHighContrastChanged != null) ...[
                const Divider(height: 1),
                SettingsRow.toggle(
                  key: const ValueKey('settings_high_contrast'),
                  title: const Text('High contrast'),
                  subtitle: const Text(
                    'Stronger colors and bolder outlines, so text and '
                    'buttons are easier to see.',
                  ),
                  value: highContrast,
                  onChanged: onHighContrastChanged,
                ),
              ],
              if (onLeftHandedChanged != null) ...[
                const Divider(height: 1),
                SettingsRow.toggle(
                  key: const ValueKey('settings_left_handed'),
                  title: const Text('Left-handed mode'),
                  subtitle: const Text(
                    'Moves the menu button and the menu to the right, and '
                    'floating buttons to the left.',
                  ),
                  value: leftHanded,
                  onChanged: onLeftHandedChanged,
                ),
              ],
            ],
          ),
        ),
        if (onThemeColorChanged != null) ...[
          sectionGap,
          QuarkSection(
            title: 'Theme color',
            child: QuarkThemeColorPicker(
              key: const ValueKey('settings_theme_color'),
              value: themeColor,
              usingDefault: followsQuarkThemeColor,
              onChanged: (picked) => onThemeColorChanged(picked.storageValue),
              onUseDefault: () => onThemeColorChanged(''),
            ),
          ),
        ],
        if (onQuarkThemeColorChanged != null) ...[
          sectionGap,
          QuarkSection(
            title: "This Quark's default",
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'The theme color for everyone who has not picked their own.',
                ),
                SizedBox(height: tokens.spacingSm),
                QuarkThemeColorPicker(
                  key: const ValueKey('settings_quark_theme_color'),
                  value: quarkThemeColor,
                  onChanged: (picked) =>
                      onQuarkThemeColorChanged(picked.storageValue),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
