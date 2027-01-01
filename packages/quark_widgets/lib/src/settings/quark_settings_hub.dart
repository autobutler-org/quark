import 'package:material_ui/material_ui.dart';

import '../layout/quark_display_features.dart';
import '../layout/quark_split_view.dart';
import '../models/settings_hub_item.dart';
import '../theme/quark_tokens.dart';
import 'quark_settings_hub/settings_hub_back_bar.dart';
import 'quark_settings_hub/settings_hub_list.dart';

/// A settings page as a list you drill into: grouped sections on a narrow
/// window, and the same list as a sidebar beside the open section on a wide
/// one.
///
/// Which section is open is the caller's state: [selectedId] in, [onSelect]
/// and [onBack] out. Below [QuarkSplitView.collapseBreakpoint] a null
/// [selectedId] shows the list alone, and a section fills the width under a
/// back strip that calls [onBack]. At or above it the list is a sidebar and
/// the content pane shows [selectedId], or the first section while that is
/// null or names no section, so a wide window never has an empty pane.
///
/// [contentBuilder] builds the section with the given id. Only the section on
/// screen is built. It fills the height it is given and scrolls itself.
///
/// [header] sits above the first group in both layouts (for example a
/// [QuarkSettingsSummaryCard]). [banner] sits above [header] on the narrow
/// list alone, so a wide window whose open section already carries its own
/// scrolling banner does not show the banner twice. When [onSearchChanged] is
/// supplied, a search field over the list finds settings by name across both
/// layouts.
///
/// It fills the height it is given, so it goes where the height is bounded,
/// such as a page scaffold's body. Nothing here animates.
///
/// Key prefixes:
/// - `settings_hub_row_<id>` on each section's row, in either layout
/// - `settings_hub_badge_<id>` on a row's count badge when non-zero
/// - `settings_hub_group_<index>` on each group's heading
/// - `settings_hub_search` on the search field when [onSearchChanged] is set
/// - `settings_hub_search_clear` on the search field's clear button
/// - `settings_hub_search_result_<keyId>` on each search result row
/// - `settings_hub_search_empty` on the empty search message
/// - `settings_hub_back` on the narrow layout's back button
/// - `settings_hub_content_<id>` on the open section
///
/// ```dart
/// QuarkSettingsHub(
///   title: 'Settings',
///   groups: const [
///     SettingsHubGroup(
///       title: 'For you',
///       items: [
///         SettingsHubItem(
///           id: 'account',
///           icon: QuarkIcons.person_outline,
///           title: 'Account',
///           description: 'Password and sign-in',
///           settings: ['Change password', 'Recovery phrase'],
///         ),
///       ],
///     ),
///   ],
///   selectedId: section,
///   searchQuery: query,
///   onSearchChanged: setQuery,
///   onSelect: (id) => context.go('/settings/$id'),
///   onBack: () => context.go('/settings'),
///   contentBuilder: (context, id) => AccountSettings(),
/// );
/// ```
class QuarkSettingsHub extends StatelessWidget {
  /// Creates the hub over [groups].
  const QuarkSettingsHub({
    required this.title,
    required this.groups,
    required this.selectedId,
    required this.onSelect,
    required this.onBack,
    required this.contentBuilder,
    this.banner,
    this.header,
    this.searchQuery,
    this.onSearchChanged,
    this.searchHint = 'Find a setting…',
    super.key,
  });

  /// The name of the whole list, read out by the back button.
  final String title;

  /// The sections, grouped, in order. A group with no items is left out.
  final List<SettingsHubGroup> groups;

  /// The id of the open section, or null for the list itself.
  final String? selectedId;

  /// Called with the id of the section whose row was tapped.
  final ValueChanged<String> onSelect;

  /// Called when the narrow layout's back button is tapped.
  final VoidCallback onBack;

  /// Builds the section with the given id.
  final Widget Function(BuildContext context, String id) contentBuilder;

  /// Shown at the very top of the narrow list alone, such as a disconnected
  /// banner that open sections already render on their own.
  final Widget? banner;

  /// Shown above the search field and first group of the list (both the
  /// narrow list and the wide sidebar), such as a [QuarkSettingsSummaryCard].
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
    final items = [for (final group in groups) ...group.items];
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= QuarkSplitView.collapseBreakpoint;
        final open =
            items.where((item) => item.id == selectedId).firstOrNull ??
            (wide ? items.firstOrNull : null);
        if (open == null) {
          return SettingsHubList(
            groups: groups,
            onSelect: onSelect,
            banner: banner,
            header: header,
            searchQuery: searchQuery,
            onSearchChanged: onSearchChanged,
            searchHint: searchHint,
          );
        }
        final content = KeyedSubtree(
          key: ValueKey('settings_hub_content_${open.id}'),
          child: contentBuilder(context, open.id),
        );
        if (!wide) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SettingsHubBackBar(
                title: open.title,
                hubTitle: title,
                onBack: onBack,
              ),
              Expanded(child: content),
            ],
          );
        }
        final split = QuarkDisplayFeatures.of(
          context,
        ).splitFor(direction: Directionality.of(context), minSeamWidth: 1);
        final list = SettingsHubList(
          groups: groups,
          onSelect: onSelect,
          selectedId: open.id,
          dense: true,
          header: header,
          searchQuery: searchQuery,
          onSearchChanged: onSearchChanged,
          searchHint: searchHint,
        );
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: split?.paneWidth ?? QuarkSplitView.defaultSidebarWidth,
              child: split == null
                  ? list
                  : QuarkDisplayFeatures.scopeToSubScreen(
                      context,
                      split.paneSubScreen,
                      child: list,
                    ),
            ),
            if (split == null)
              VerticalDivider(width: 1, color: tokens.border)
            else
              SizedBox(
                width: split.seamWidth,
                child: Center(
                  child: VerticalDivider(width: 1, color: tokens.border),
                ),
              ),
            Expanded(
              child: split == null
                  ? content
                  : QuarkDisplayFeatures.scopeToSubScreen(
                      context,
                      split.contentSubScreen,
                      child: content,
                    ),
            ),
          ],
        );
      },
    );
  }
}
