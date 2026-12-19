import 'package:flutter/widgets.dart';

/// One section a [QuarkSettingsHub] lists: an icon, a name, and a line saying
/// what is inside.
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
  });

  /// What callbacks carry, and the tail of the row's key.
  final String id;

  /// The glyph in front of the name.
  final IconData icon;

  /// The section's name.
  final String title;

  /// One line under the name saying what the section holds. The sidebar of
  /// the wide layout leaves it out.
  final String? description;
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
