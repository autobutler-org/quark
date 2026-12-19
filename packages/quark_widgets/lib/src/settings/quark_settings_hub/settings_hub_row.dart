import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/settings_hub_item.dart';
import '../../theme/quark_tokens.dart';

/// One row of a [SettingsHubList]: the section's glyph on a tile, its name,
/// and, unless [dense], the line saying what it holds and a chevron.
///
/// [selected] fills the row with the accent, which is how the wide layout's
/// sidebar marks the section on screen.
///
/// Key prefixes: `settings_hub_row_<id>` on the row.
class SettingsHubRow extends StatelessWidget {
  /// Creates the row for [item].
  const SettingsHubRow({
    required this.item,
    required this.onTap,
    this.selected = false,
    this.dense = false,
    super.key,
  });

  /// The section this row opens.
  final SettingsHubItem item;

  /// Called when the row is tapped.
  final VoidCallback onTap;

  /// Whether this row's section is the one on screen.
  final bool selected;

  /// Whether the row is a sidebar entry: no description and no chevron.
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final description = dense ? null : item.description;
    return ListTile(
      key: ValueKey('settings_hub_row_${item.id}'),
      selected: selected,
      selectedTileColor: tokens.primary,
      selectedColor: tokens.primaryForeground,
      shape: dense
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(tokens.radiusMd),
            )
          : null,
      leading: dense
          ? Icon(item.icon)
          : DecoratedBox(
              decoration: BoxDecoration(
                color: tokens.sidebar,
                borderRadius: BorderRadius.circular(tokens.radiusMd),
              ),
              child: Padding(
                padding: EdgeInsets.all(tokens.spacingSm),
                child: Icon(item.icon, color: tokens.secondaryForeground),
              ),
            ),
      title: Text(item.title),
      subtitle: description == null ? null : Text(description),
      trailing: dense
          ? null
          : Icon(QuarkIcons.chevron_right, color: tokens.mutedForeground),
      onTap: onTap,
    );
  }
}
