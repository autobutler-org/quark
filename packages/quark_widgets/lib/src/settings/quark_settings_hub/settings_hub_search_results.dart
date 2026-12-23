import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/settings_hub_item.dart';
import '../../theme/quark_tokens.dart';

/// One search result inside a [SettingsHubList]: either a specific setting
/// inside a section, or the section itself.
@immutable
class SettingsHubSearchMatch {
  /// Creates a match that opens [sectionId] when tapped.
  const SettingsHubSearchMatch({
    required this.keyId,
    required this.sectionId,
    required this.icon,
    required this.title,
    this.subtitle,
  });

  /// Stable suffix for the result row's [ValueKey].
  final String keyId;

  /// The [SettingsHubItem.id] passed to `onSelect` when tapped.
  final String sectionId;

  /// The section's glyph.
  final IconData icon;

  /// The matched setting name or section title.
  final String title;

  /// Where the setting lives (the section title) or the section's status line.
  final String? subtitle;
}

/// Finds every setting or section in [groups] whose text contains every word
/// in [query], case-insensitively.
///
/// When specific entries in [SettingsHubItem.settings] match, each matching
/// setting is returned with its section's name as the subtitle so a user
/// searching for "High contrast" or "Recovery phrase" sees the setting itself.
/// Otherwise, if the section's title, description, or group heading matches,
/// the section row itself is returned.
List<SettingsHubSearchMatch> matchSettingsHubItems(
  List<SettingsHubGroup> groups,
  String query,
) {
  final tokens = query
      .trim()
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((t) => t.isNotEmpty)
      .toList();
  if (tokens.isEmpty) return const [];

  bool matchesAll(String haystack) {
    final lower = haystack.toLowerCase();
    return tokens.every(lower.contains);
  }

  final results = <SettingsHubSearchMatch>[];
  for (final group in groups) {
    for (final item in group.items) {
      final matchedSettings = <String>[];
      for (final setting in item.settings) {
        if (matchesAll('$setting ${item.title} ${group.title}')) {
          matchedSettings.add(setting);
        }
      }
      if (matchedSettings.isNotEmpty) {
        for (final (index, setting) in matchedSettings.indexed) {
          results.add(
            SettingsHubSearchMatch(
              keyId: '${item.id}_$index',
              sectionId: item.id,
              icon: item.icon,
              title: setting,
              subtitle: item.title,
            ),
          );
        }
      } else {
        final sectionText =
            '${item.title} ${item.description ?? ''} ${group.title}';
        if (matchesAll(sectionText)) {
          results.add(
            SettingsHubSearchMatch(
              keyId: item.id,
              sectionId: item.id,
              icon: item.icon,
              title: item.title,
              subtitle: item.description,
            ),
          );
        }
      }
    }
  }
  return results;
}

/// The filtered results shown by [SettingsHubList] while a search query is
/// active.
///
/// Key prefixes:
/// - `settings_hub_search_result_<keyId>` on each matched row
/// - `settings_hub_search_empty` on the empty message when nothing matches
class SettingsHubSearchResults extends StatelessWidget {
  /// Creates the search results view for [query] across [groups].
  const SettingsHubSearchResults({
    required this.groups,
    required this.query,
    required this.onSelect,
    this.selectedId,
    this.dense = false,
    super.key,
  });

  /// The full list of groups to search.
  final List<SettingsHubGroup> groups;

  /// The non-empty search text.
  final String query;

  /// Called with the matched section's id when a result is tapped.
  final ValueChanged<String> onSelect;

  /// The currently open section id, highlighted when [dense].
  final String? selectedId;

  /// Whether the results are drawn inside the wide sidebar.
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    final matches = matchSettingsHubItems(groups, query);

    if (matches.isEmpty) {
      return Padding(
        key: const ValueKey('settings_hub_search_empty'),
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacingSm,
          vertical: tokens.spacingLg,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'No settings match "${query.trim()}".',
              style: textTheme.bodyMedium?.copyWith(color: tokens.foreground),
            ),
            SizedBox(height: tokens.spacingXs),
            Text(
              'Try another word, like theme, backup, or password.',
              style: textTheme.bodySmall?.copyWith(
                color: tokens.mutedForeground,
              ),
            ),
          ],
        ),
      );
    }

    return Material(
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
          for (final (index, match) in matches.indexed) ...[
            if (index > 0 && !dense) Divider(height: 1, color: tokens.border),
            ListTile(
              key: ValueKey('settings_hub_search_result_${match.keyId}'),
              selected: dense && match.sectionId == selectedId,
              selectedTileColor: tokens.primary,
              selectedColor: tokens.primaryForeground,
              shape: dense
                  ? RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(tokens.radiusMd),
                    )
                  : null,
              leading: dense
                  ? Icon(match.icon)
                  : DecoratedBox(
                      decoration: BoxDecoration(
                        color: tokens.sidebar,
                        borderRadius: BorderRadius.circular(tokens.radiusMd),
                      ),
                      child: Padding(
                        padding: EdgeInsets.all(tokens.spacingSm),
                        child: Icon(
                          match.icon,
                          color: tokens.secondaryForeground,
                        ),
                      ),
                    ),
              title: Text(match.title),
              subtitle: match.subtitle == null ? null : Text(match.subtitle!),
              trailing: dense
                  ? null
                  : Icon(
                      QuarkIcons.chevron_right,
                      color: tokens.mutedForeground,
                    ),
              onTap: () => onSelect(match.sectionId),
            ),
          ],
        ],
      ),
    );
  }
}
