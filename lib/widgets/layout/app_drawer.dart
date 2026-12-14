import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/controllers/chat_unread_controller.dart';
import 'package:quark/controllers/data_protection_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/host_display.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// [QuarkDrawer] wired to the router, so every top-level page opens the same
/// drawer.
///
/// Every top-level page used to build the drawer itself, row by row, so a new
/// destination meant the same edit on every page, and one missed left that
/// page's drawer without it. Each
/// row goes to its page with `context.go`; the row for the page the drawer
/// was opened from closes the drawer instead.
///
/// The apps lead, in [apps] order (filtered to the account's granted apps
/// from [AppSettings.apps], #4114), and the pages for looking after the Quark
/// follow under "Manage" (#2046). Trash has no row: Files and Photos lead to
/// it, and `/trash` still opens it (#4153). Until an account can pin apps
/// (#4120), every granted account sees those apps first and no "More apps" row.
///
/// Admin-only pages are offered to admins only, following
/// [AppSettings.isAdmin]. App rows follow [AppSettings.apps]. Both decide what
/// the drawer shows and nothing more: the router checks with the Quark before
/// opening an admin-only page and redirects disallowed app routes, and the Quark
/// refuses unauthorized requests either way.
///
/// Under the header, every account reads one line about its backups (#4447):
/// "Two copies. Last checked Tuesday." or "Only on this Quark.", from the
/// Quark's protection status, loaded as the drawer opens and again when a
/// backup finishes or is checked. An admin taps it through to Storage; for
/// anyone else it is text. Until the status loads, or if it cannot, there is
/// no line.
///
/// The header names the active Quark (#2033) and, with more than one saved,
/// switches between them (#2230). Switching goes through login: the router's
/// gate forwards a Quark you are signed in to on to its landing page, and one
/// you are not to its sign-in or setup page.
class AppDrawer extends StatefulWidget {
  /// Creates the drawer for the page [activeSection] names.
  const AppDrawer({
    required this.activeSection,
    this.unread,
    this.protection,
    super.key,
  });

  /// The page the drawer is opened from.
  final QuarkDrawerSection activeSection;

  /// The unread counts to show instead of the app's; tests pass one.
  final ChatUnreadController? unread;

  /// The protection status to show instead of a fresh one; tests pass one.
  /// The drawer disposes only one it made.
  final DataProtectionController? protection;

  /// The apps every account is offered, in the order the drawer lists them.
  static const apps = [
    QuarkDrawerSection.files,
    QuarkDrawerSection.photos,
    QuarkDrawerSection.music,
    QuarkDrawerSection.videos,
    QuarkDrawerSection.calendar,
    QuarkDrawerSection.docs,
    QuarkDrawerSection.sheets,
    QuarkDrawerSection.slides,
    QuarkDrawerSection.books,
    QuarkDrawerSection.chat,
    QuarkDrawerSection.vault,
  ];

  /// Whether [section] is permitted by [grantedApps] (#4114).
  static bool isSectionAllowed(
    QuarkDrawerSection section,
    Set<String> grantedApps,
  ) => switch (section) {
    QuarkDrawerSection.files ||
    QuarkDrawerSection.trash ||
    QuarkDrawerSection.music => grantedApps.contains(AppId.files),
    QuarkDrawerSection.photos => grantedApps.contains(AppId.photos),
    QuarkDrawerSection.videos =>
      grantedApps.contains(AppId.files) || grantedApps.contains(AppId.photos),
    QuarkDrawerSection.calendar => grantedApps.contains(AppId.calendar),
    QuarkDrawerSection.docs => grantedApps.contains(AppId.docs),
    QuarkDrawerSection.sheets => grantedApps.contains(AppId.sheets),
    QuarkDrawerSection.slides => grantedApps.contains(AppId.slides),
    QuarkDrawerSection.books => grantedApps.contains(AppId.books),
    QuarkDrawerSection.chat => grantedApps.contains(AppId.chat),
    QuarkDrawerSection.vault => grantedApps.contains(AppId.vault),
    QuarkDrawerSection.admin || QuarkDrawerSection.settings => true,
  };

  /// The route [section] opens.
  static String routeFor(QuarkDrawerSection section) => switch (section) {
    QuarkDrawerSection.files => AppRoutes.files,
    QuarkDrawerSection.photos => AppRoutes.photos,
    QuarkDrawerSection.music => AppRoutes.music,
    QuarkDrawerSection.videos => AppRoutes.videos,
    QuarkDrawerSection.calendar => AppRoutes.calendar,
    QuarkDrawerSection.trash => AppRoutes.trash,
    QuarkDrawerSection.docs => AppRoutes.docs,
    QuarkDrawerSection.sheets => AppRoutes.sheets,
    QuarkDrawerSection.slides => AppRoutes.slides,
    QuarkDrawerSection.books => AppRoutes.books,
    QuarkDrawerSection.chat => AppRoutes.chat,
    QuarkDrawerSection.admin => AppRoutes.admin,
    QuarkDrawerSection.vault => AppRoutes.vault,
    QuarkDrawerSection.settings => AppRoutes.settings,
  };

  @override
  State<AppDrawer> createState() => _AppDrawerState();
}

class _AppDrawerState extends State<AppDrawer> {
  late final ChatUnreadController _unread =
      widget.unread ?? ChatUnreadController.instance;

  late final DataProtectionController _protection =
      widget.protection ?? DataProtectionController();

  @override
  void initState() {
    super.initState();
    if (AppSettings.instance.hasApp(AppId.chat)) {
      unawaited(_unread.refresh());
    }
    unawaited(_protection.load());
  }

  @override
  void dispose() {
    if (widget.protection == null) _protection.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final activeSection = widget.activeSection;
    final settings = AppSettings.instance;

    Future<void> selectHost(int index) async {
      // Captured first: the drawer's context is gone once it closes.
      final router = GoRouter.of(context);
      Navigator.of(context).pop();
      if (index == settings.activeIndex) return;
      await settings.setActiveIndex(index);
      router.go(AppRoutes.login);
    }

    return ListenableBuilder(
      listenable: Listenable.merge([
        settings.isAdmin,
        settings.apps,
        settings.activeHostNotifier,
        _unread,
        _protection,
      ]),
      builder: (context, _) {
        final admin = settings.isAdmin.value;
        final grantedApps = settings.effectiveApps;
        final status = _protection.status;
        final level = _protection.level;
        return QuarkDrawer(
          activeSection: activeSection,
          hosts: [
            for (final host in settings.hosts)
              HostItem(
                name: host.name,
                address: shortHostAddress(host.hostAddress),
              ),
          ],
          activeHostIndex: settings.activeIndex,
          onSelectHost: selectHost,
          apps: [
            for (final section in AppDrawer.apps)
              if (AppDrawer.isSectionAllowed(section, grantedApps)) section,
          ],
          hasUnreadChat: _unread.hasUnread,
          status: status == null || level == null
              ? null
              : DataProtectionSummaryLine(
                  level: level,
                  copies: status.copies,
                  lastCheckedAt: status.lastCheckedAt,
                  onTap: admin
                      ? () => context.go(AppRoutes.adminTab(AdminTab.storage))
                      : null,
                ),
          manage: [
            // Every Quark admin tab but Jobs is admin-only (#4151), People
            // included now that it took in the Users page (#4152); a member
            // reaches Jobs from the jobs badge instead.
            if (admin) QuarkDrawerSection.admin,
            QuarkDrawerSection.settings,
          ],
          onSelect: (section) => section == activeSection
              ? Navigator.of(context).pop()
              : context.go(AppDrawer.routeFor(section)),
        );
      },
    );
  }
}
