import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/host_item.dart';
import '../models/quark_menu_entry.dart';
import '../theme/quark_tokens.dart';
import 'quark_chrome.dart';
import 'quark_drawer/quark_drawer_app_rows.dart';
import 'quark_drawer/quark_drawer_group_label.dart';
import 'quark_drawer/quark_drawer_header.dart';
import 'quark_drawer/quark_drawer_more_row.dart';
import 'quark_drawer/quark_drawer_row.dart';

/// The top-level destinations in [QuarkDrawer], one per main page, each with
/// the icon and name its row shows.
enum QuarkDrawerSection {
  /// The file browser.
  files(QuarkIcons.storage, 'Files'),

  /// The photo library.
  photos(QuarkIcons.photo_library, 'Photos'),

  /// The music library.
  music(QuarkIcons.music_note, 'Music'),

  /// The theater: films and shows from the Movies and TV folders (#4709).
  videos(QuarkIcons.movie_outlined, 'Videos'),

  /// The household calendar.
  calendar(QuarkIcons.calendar_month_outlined, 'Calendar'),

  /// Deleted files waiting to be restored or purged. Files and Photos lead
  /// there; the drawer offers no row for it (#4153), but the trash page still
  /// opens the drawer with it marked as the current page.
  trash(QuarkIcons.delete_outline, 'Trash'),

  /// The document list.
  docs(QuarkIcons.description_outlined, 'Docs'),

  /// The spreadsheet list.
  sheets(QuarkIcons.table_chart_outlined, 'Sheets'),

  /// The presentation list.
  slides(QuarkIcons.slideshow_outlined, 'Slides'),

  /// The book list: every PDF and EPUB on the Quark.
  books(QuarkIcons.menu_book_outlined, 'Books'),

  /// RSS/Atom feed reader (#3716).
  feeds(QuarkIcons.rss_feed, 'Feeds'),

  /// Chat.
  chat(QuarkIcons.forum_outlined, 'Chat'),

  /// The encrypted vault.
  vault(QuarkIcons.lock_outline, 'Vault'),

  /// App settings.
  settings(QuarkIcons.settings_outlined, 'Settings');

  const QuarkDrawerSection(this.icon, this.label);

  /// The icon on the section's row.
  final IconData icon;

  /// The section's name, as its row reads.
  final String label;
}

/// The app's navigation drawer: the apps an account uses first, the rest
/// under a "More apps" row, then the pages for looking after the Quark
/// (#4153).
///
/// Everything it lists is data the caller passes, in the order to show it:
///
/// - [apps] lead under an "Apps" heading. They are the account's own: the app
///   it lands on, then the ones it pinned.
/// - [moreApps] sit under a "More apps" row below them, shown while
///   [moreAppsExpanded] is true. The drawer keeps no state of its own:
///   tapping the row calls [onMoreAppsChanged] with the opposite of
///   [moreAppsExpanded], and the caller remembers it. Empty draws no row.
/// - [manage] follows under a "Manage" heading (#2046), such as Settings.
///
/// Each heading is drawn only when it has a row under it, and a screen reader
/// hears it as a heading, so either group can be jumped to (#3187). A section
/// the account cannot use is simply left out of every list.
///
/// The drawer navigates nothing itself. A tapped row calls [onSelect] with its
/// section and the page routes, so the package stays free of the router.
///
/// The header names the Quark on screen, [hosts] at [activeHostIndex] (#2033).
/// With two or more [hosts] it opens a menu beneath it listing each one, the
/// active one checked (#2230). On a phone it is that name alone; a wider
/// screen adds the wordmark above it and the address below (#4153).
///
/// With [hasUnreadChat], the Chat row ends its label in a small dot that a
/// screen reader reads as "Unread messages". While Chat is hidden under a
/// closed "More apps" row, that row carries the dot instead. Whether anything
/// is unread is the caller's to know; without a Chat row there is no dot.
///
/// When [onPinChanged] is provided, eligible app rows in [apps] and [moreApps]
/// (all of them unless narrowed by [pinnableApps]) offer a right-click menu
/// with `"Put first in the menu"` or `"Remove from the top"` depending on
/// membership in [pinnedApps]. Rows in [manage] are never pinnable.
///
/// Holding an app row for 800 ms lifts it, and dragging moves it (#5264). The
/// hold is longer than the platform's long press so nobody moves an app by
/// accident. [apps] and [moreApps] are reordered separately, through
/// [onAppsReordered] and [onMoreAppsReordered], and a row cannot be dragged
/// from one to the other. The drawer keeps no order of its own: it shows the
/// lists it is passed. Rows in [manage] never move.
///
/// Key prefixes: `drawer_<section>` on each row, for example `drawer_photos`
/// and `drawer_settings`; `drawer_pin_<section>` and `drawer_unpin_<section>`
/// on a pinnable app row's menu items;
/// `drawer_chat_unread` on the Chat row's unread dot; `drawer_more_apps` on
/// the "More apps" row and `drawer_more_apps_unread` on its dot;
/// `drawer_group_apps` and `drawer_group_manage` on the headings;
/// `drawer_wordmark` on the product name; `drawer_host` on the header when it
/// names a Quark; `drawer_host_header` on the button that opens the switcher,
/// and `drawer_host_<index>` on each Quark in it.
///
/// ```dart
/// QuarkDrawer(
///   activeSection: QuarkDrawerSection.photos,
///   hosts: const [
///     HostItem(name: 'Home', address: 'quark.local'),
///     HostItem(name: 'Cabin', address: 'cabin.local:8443'),
///   ],
///   activeHostIndex: 0,
///   onSelectHost: (index) => settings.setActiveIndex(index),
///   apps: const [QuarkDrawerSection.files, QuarkDrawerSection.photos],
///   moreApps: const [QuarkDrawerSection.calendar, QuarkDrawerSection.chat],
///   moreAppsExpanded: showMore,
///   onMoreAppsChanged: (open) => setState(() => showMore = open),
///   onAppsReordered: (apps) => controller.saveOrder(apps),
///   manage: const [QuarkDrawerSection.settings],
///   onSelect: (section) => context.go(routeFor(section)),
/// );
/// ```
class QuarkDrawer extends StatelessWidget {
  /// Creates a drawer with [activeSection] marked as current.
  const QuarkDrawer({
    required this.activeSection,
    this.hosts = const [],
    this.activeHostIndex = -1,
    this.onSelectHost,
    this.apps = const [],
    this.moreApps = const [],
    this.moreAppsExpanded = false,
    this.onMoreAppsChanged,
    this.manage = const [],
    this.pinnedApps = const {},
    this.pinnableApps,
    this.onPinChanged,
    this.onAppsReordered,
    this.onMoreAppsReordered,
    this.onSelect,
    this.hasUnreadChat = false,
    super.key,
  });

  /// Menu label shown on an unpinned app row to pin it to the top.
  static const String pinLabel = 'Put first in the menu';

  /// Menu label shown on a pinned app row to unpin it from the top.
  static const String unpinLabel = 'Remove from the top';

  /// The page the drawer was opened from, drawn as selected.
  final QuarkDrawerSection activeSection;

  /// Every saved Quark, in the order the switcher lists them. Empty shows the
  /// product name alone — the honest header before a Quark is chosen.
  final List<HostItem> hosts;

  /// The index into [hosts] of the Quark being browsed. Out of range shows the
  /// product name alone.
  final int activeHostIndex;

  /// Called with the index of the Quark picked from the switcher, including
  /// the active one: whether that is a no-op is the caller's call. Null, or
  /// fewer than two [hosts], leaves the header a label.
  final ValueChanged<int>? onSelectHost;

  /// The apps listed first, in this order, under the "Apps" heading.
  final List<QuarkDrawerSection> apps;

  /// The apps under the "More apps" row, in this order. Empty draws no row.
  final List<QuarkDrawerSection> moreApps;

  /// Whether [moreApps] are shown below their row.
  final bool moreAppsExpanded;

  /// Called with the state the "More apps" row asks for when it is tapped:
  /// the opposite of [moreAppsExpanded]. Null draws the row disabled.
  final ValueChanged<bool>? onMoreAppsChanged;

  /// The pages for looking after the Quark, in this order, under the "Manage"
  /// heading.
  final List<QuarkDrawerSection> manage;

  /// App sections currently pinned by the account, shown with the unpin action
  /// when [onPinChanged] is provided.
  final Set<QuarkDrawerSection> pinnedApps;

  /// Optional subset of sections in [apps] and [moreApps] that can be pinned
  /// or unpinned. Null allows pinning every section in [apps] and [moreApps].
  final Set<QuarkDrawerSection>? pinnableApps;

  /// Called when the user chooses to pin (`true`) or unpin (`false`) an app
  /// row from its right-click menu. Null omits the menu.
  final FutureOr<void> Function(QuarkDrawerSection section, bool pinned)?
  onPinChanged;

  /// Called with all of [apps] in their new order when one is dragged to
  /// another place among them. Null keeps them where they are.
  final ValueChanged<List<QuarkDrawerSection>>? onAppsReordered;

  /// Called with all of [moreApps] in their new order when one is dragged to
  /// another place among them. Null keeps them where they are.
  final ValueChanged<List<QuarkDrawerSection>>? onMoreAppsReordered;

  /// Called with the section of the row that was tapped. Null draws every row
  /// disabled.
  final FutureOr<void> Function(QuarkDrawerSection section)? onSelect;

  /// Whether a chat channel has messages this account has not read. Draws a
  /// dot on the Chat row, or on a closed "More apps" row hiding it; without
  /// a Chat row it draws nothing.
  final bool hasUnreadChat;

  @override
  Widget build(BuildContext context) {
    // The drawer is chrome: its rows wear the chrome's text colors.
    final tokens = QuarkTokens.of(context).onChrome;
    final onSelect = this.onSelect;
    final onMoreAppsChanged = this.onMoreAppsChanged;
    final onPinChanged = this.onPinChanged;
    final pinnableApps = this.pinnableApps;

    Widget row(
      QuarkDrawerSection section, {
      bool allowPin = false,
      int? dragIndex,
    }) {
      final unread = section == QuarkDrawerSection.chat && hasUnreadChat;
      final canPin =
          allowPin &&
          onPinChanged != null &&
          (pinnableApps == null || pinnableApps.contains(section));
      final isPinned = pinnedApps.contains(section);
      final menuEntries = canPin
          ? [
              QuarkMenuEntry(
                key: ValueKey(
                  isPinned
                      ? 'drawer_unpin_${section.name}'
                      : 'drawer_pin_${section.name}',
                ),
                label: isPinned ? unpinLabel : pinLabel,
                onSelected: () => onPinChanged(section, !isPinned),
              ),
            ]
          : const <QuarkMenuEntry>[];
      return QuarkDrawerRow(
        key: ValueKey('drawer_${section.name}'),
        icon: section.icon,
        label: section.label,
        selected: section == activeSection,
        unread: unread,
        unreadKey: unread ? const ValueKey('drawer_chat_unread') : null,
        menuEntries: menuEntries,
        dragIndex: dragIndex,
        onTap: onSelect == null ? null : () => onSelect(section),
      );
    }

    Widget appRow(QuarkDrawerSection section, int? dragIndex) =>
        row(section, allowPin: true, dragIndex: dragIndex);

    final moreUnread =
        !moreAppsExpanded &&
        hasUnreadChat &&
        moreApps.contains(QuarkDrawerSection.chat);

    return QuarkChrome(
      child: ListTileTheme.merge(
        textColor: tokens.foreground,
        iconColor: tokens.secondaryForeground,
        selectedColor: tokens.primary,
        minTileHeight: kMinInteractiveDimension,
        minVerticalPadding: tokens.spacingSm,
        horizontalTitleGap: tokens.spacingSm,
        contentPadding: EdgeInsets.symmetric(horizontal: tokens.spacingMd),
        titleTextStyle: Theme.of(context).textTheme.bodyMedium,
        child: Drawer(
          child: CustomScrollView(
            slivers: [
              SliverList.list(
                children: [
                  QuarkDrawerHeader(
                    hosts: hosts,
                    activeHostIndex: activeHostIndex,
                    onSelectHost: onSelectHost,
                  ),
                  if (apps.isNotEmpty || moreApps.isNotEmpty)
                    const QuarkDrawerGroupLabel(
                      key: ValueKey('drawer_group_apps'),
                      label: 'Apps',
                      divider: false,
                    ),
                ],
              ),
              QuarkDrawerAppRows(
                sections: apps,
                rowBuilder: appRow,
                onReorder: onAppsReordered,
              ),
              if (moreApps.isNotEmpty) ...[
                SliverToBoxAdapter(
                  child: QuarkDrawerMoreRow(
                    key: const ValueKey('drawer_more_apps'),
                    expanded: moreAppsExpanded,
                    unread: moreUnread,
                    unreadKey: moreUnread
                        ? const ValueKey('drawer_more_apps_unread')
                        : null,
                    onTap: onMoreAppsChanged == null
                        ? null
                        : () => onMoreAppsChanged(!moreAppsExpanded),
                  ),
                ),
                if (moreAppsExpanded)
                  QuarkDrawerAppRows(
                    sections: moreApps,
                    rowBuilder: appRow,
                    onReorder: onMoreAppsReordered,
                  ),
              ],
              SliverList.list(
                children: [
                  if (manage.isNotEmpty)
                    QuarkDrawerGroupLabel(
                      key: const ValueKey('drawer_group_manage'),
                      label: 'Manage',
                      divider: apps.isNotEmpty || moreApps.isNotEmpty,
                    ),
                  for (final section in manage) row(section),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
