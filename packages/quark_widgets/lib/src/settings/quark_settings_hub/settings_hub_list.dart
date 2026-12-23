import 'package:material_ui/material_ui.dart';

import '../../models/settings_hub_item.dart';
import '../../theme/quark_tokens.dart';
import 'settings_hub_row.dart';
import 'settings_hub_search_field.dart';
import 'settings_hub_search_results.dart';

/// The grouped list of sections in a [QuarkSettingsHub], scrolling itself.
///
/// On its own page it draws each group as a card of full rows. [dense] is
/// the wide layout's sidebar: the same groups as plain one-line rows, with
/// [selectedId] filled in. When [onSearchChanged] is set, a search field sits
/// above the groups and filters settings by name while [searchQuery] is
/// non-empty.
///
/// Key prefixes: `settings_hub_group_<index>` on each group's heading,
/// [SettingsHubRow]'s `settings_hub_row_<id>`, [SettingsHubSearchField]'s
/// `settings_hub_search`, and [SettingsHubSearchResults]'s
/// `settings_hub_search_result_<keyId>` and `settings_hub_search_empty`.
class SettingsHubList extends StatelessWidget {
  /// Creates the list of [groups].
  const SettingsHubList({
    required this.groups,
    required this.onSelect,
    this.selectedId,
    this.dense = false,
    this.banner,
    this.header,
    this.searchQuery,
    this.onSearchChanged,
    this.searchHint = 'Find a setting…',
    super.key,
  });

  /// The groups, in order. A group with no items is left out.
  final List<SettingsHubGroup> groups;

  /// Called with the id of the row that was tapped.
  final ValueChanged<String> onSelect;

  /// The id of the section on screen, marked when [dense].
  final String? selectedId;

  /// Whether this is the sidebar of the wide layout.
  final bool dense;

  /// Shown at the very top of the narrow list, such as a disconnected banner.
  final Widget? banner;

  /// Shown above the search field and groups, such as a summary card.
  final Widget? header;

  /// The current search text, when search is enabled.
  final String? searchQuery;

  /// Called as the user edits or clears the search field. Null hides search.
  final ValueChanged<String>? onSearchChanged;

  /// Placeholder inside the search field.
  final String searchHint;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    final shown = [
      for (final group in groups)
        if (group.items.isNotEmpty) group,
    ];
    final query = searchQuery ?? '';
    final searching = onSearchChanged != null && query.trim().isNotEmpty;
    final gap = dense ? tokens.spacingSm : tokens.spacingMd;

    return ListView(
      padding: EdgeInsets.all(dense ? tokens.spacingSm : tokens.spacingMd),
      children: [
        if (banner != null) ...[banner!, SizedBox(height: gap)],
        if (header != null) ...[header!, SizedBox(height: gap)],
        if (onSearchChanged != null) ...[
          SettingsHubSearchField(
            query: query,
            onChanged: onSearchChanged!,
            hintText: searchHint,
          ),
          SizedBox(height: gap),
        ],
        if (searching)
          SettingsHubSearchResults(
            groups: shown,
            query: query,
            onSelect: onSelect,
            selectedId: selectedId,
            dense: dense,
          )
        else
          for (final (index, group) in shown.indexed) ...[
            if (index > 0) SizedBox(height: tokens.spacingLg),
            Padding(
              key: ValueKey('settings_hub_group_$index'),
              padding: EdgeInsets.symmetric(horizontal: tokens.spacingSm),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    group.title,
                    style: textTheme.titleSmall?.copyWith(
                      color: tokens.mutedForeground,
                    ),
                  ),
                  if (group.note != null && !dense)
                    Text(
                      group.note!,
                      style: textTheme.bodySmall?.copyWith(
                        color: tokens.mutedForeground,
                      ),
                    ),
                ],
              ),
            ),
            SizedBox(height: tokens.spacingSm),
            Material(
              color: dense ? Colors.transparent : tokens.card,
              shape: dense
                  ? null
                  : RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(tokens.radiusLg),
                      side: BorderSide(color: tokens.border),
                    ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  for (final (row, item) in group.items.indexed) ...[
                    if (row > 0 && !dense)
                      Divider(height: 1, color: tokens.border),
                    SettingsHubRow(
                      item: item,
                      dense: dense,
                      selected: dense && item.id == selectedId,
                      onTap: () => onSelect(item.id),
                    ),
                  ],
                ],
              ),
            ),
          ],
      ],
    );
  }
}
