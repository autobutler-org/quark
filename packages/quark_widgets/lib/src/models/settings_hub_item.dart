import 'package:flutter/widgets.dart';

/// The color role of a count badge on a [SettingsHubItem].
enum SettingsHubBadgeTone {
  /// Routine count, such as a request waiting or work in progress.
  accent,

  /// Something that needs attention, such as a health alert or staged update.
  warning,
}

/// The status tone of the health line in a [QuarkSettingsSummaryCard].
enum SettingsHealthTone {
  /// The Quark is healthy and answering normally.
  good,

  /// There is a warning or alert worth checking.
  warning,

  /// The Quark cannot be reached or has a critical issue.
  error,

  /// Health has not loaded yet or no Quark is configured.
  neutral,
}

/// One section a [QuarkSettingsHub] lists: an icon, a name, a status line,
/// an optional count badge, and searchable setting names inside the section.
///
/// The package's own value for a settings section, so the hub knows nothing
/// of the app's routes. Callbacks come back out with the [id].
@immutable
class SettingsHubItem {
  /// Creates a section called [title], known to the caller as [id].
  const SettingsHubItem({
    required this.id,
    required this.icon,
    required this.title,
    this.description,
    this.badgeCount = 0,
    this.badgeLabel,
    this.badgeTone = SettingsHubBadgeTone.accent,
    this.settings = const [],
  });

  /// What callbacks carry, and the tail of the row's key.
  final String id;

  /// The glyph in front of the name.
  final IconData icon;

  /// The section's name.
  final String title;

  /// One line under the name saying what the section holds or its live status.
  /// The sidebar of the wide layout leaves it out.
  final String? description;

  /// A count shown as a badge on the row (such as pending requests or active
  /// jobs). Zero hides the badge.
  final int badgeCount;

  /// What a screen reader hears for the badge, such as "1 request waiting".
  /// Null reads the count alone.
  final String? badgeLabel;

  /// The badge's color role.
  final SettingsHubBadgeTone badgeTone;

  /// Individual setting names inside this section that search matches against
  /// (for example "High contrast" or "Change password").
  final List<String> settings;
}

/// A titled run of [SettingsHubItem]s in a [QuarkSettingsHub], such as the
/// sections that change the Quark for everyone.
@immutable
class SettingsHubGroup {
  /// Creates a group headed [title] holding [items].
  const SettingsHubGroup({required this.title, required this.items, this.note});

  /// The heading over the group.
  final String title;

  /// A line under the heading that applies to every section in the group.
  final String? note;

  /// The sections, in order.
  final List<SettingsHubItem> items;
}
