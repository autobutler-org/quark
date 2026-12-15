import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/controllers/chat_unread_controller.dart';
import 'package:quark/controllers/data_protection_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/users_service.dart';
import 'package:quark/utils/error_text.dart';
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
/// The apps lead, in [apps] order when the account has no pins, or split into
/// the opening app plus pinned apps in pin order followed by a collapsible
/// "More apps" row whose expansion state lives locally on the device in
/// [AppSettings.drawerMoreAppsExpanded] (#4662). Every app is filtered to the
/// account's granted apps from [AppSettings.apps] (#4114), and the pages for
/// looking after the Quark follow under "Manage" (#2046). Trash has no row:
/// Files and Photos lead to it, and `/trash` still opens it (#4153).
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
    this.savePinnedApps,
    super.key,
  });

  /// The page the drawer is opened from.
  final QuarkDrawerSection activeSection;

  /// The unread counts to show instead of the app's; tests pass one.
  final ChatUnreadController? unread;

  /// The protection status to show instead of a fresh one; tests pass one.
  /// The drawer disposes only one it made.
  final DataProtectionController? protection;

  /// Saves updated pinned app ids instead of [UsersService.setMyPinnedApps];
  /// tests pass one.
  final Future<List<String>> Function(List<String> appIds)? savePinnedApps;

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
    QuarkDrawerSection.feeds,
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
    QuarkDrawerSection.feeds => grantedApps.isNotEmpty,
    QuarkDrawerSection.chat => grantedApps.contains(AppId.chat),
    QuarkDrawerSection.vault => grantedApps.contains(AppId.vault),
    QuarkDrawerSection.admin || QuarkDrawerSection.settings => true,
  };

  /// The grantable app id governing pinning for [section], or null when
  /// [section] cannot be pinned on its own.
  static String? appIdForSection(QuarkDrawerSection section) =>
      switch (section) {
        QuarkDrawerSection.files => AppId.files,
        QuarkDrawerSection.photos => AppId.photos,
        QuarkDrawerSection.calendar => AppId.calendar,
        QuarkDrawerSection.docs => AppId.docs,
        QuarkDrawerSection.sheets => AppId.sheets,
        QuarkDrawerSection.slides => AppId.slides,
        QuarkDrawerSection.books => AppId.books,
        QuarkDrawerSection.chat => AppId.chat,
        QuarkDrawerSection.vault => AppId.vault,
        QuarkDrawerSection.music ||
        QuarkDrawerSection.videos ||
        QuarkDrawerSection.feeds ||
        QuarkDrawerSection.trash ||
        QuarkDrawerSection.admin ||
        QuarkDrawerSection.settings => null,
      };

  /// The primary drawer section for grantable [appId], or null when unknown.
  static QuarkDrawerSection? sectionForAppId(String appId) => switch (appId) {
    AppId.files => QuarkDrawerSection.files,
    AppId.photos => QuarkDrawerSection.photos,
    AppId.calendar => QuarkDrawerSection.calendar,
    AppId.docs => QuarkDrawerSection.docs,
    AppId.sheets => QuarkDrawerSection.sheets,
    AppId.slides => QuarkDrawerSection.slides,
    AppId.books => QuarkDrawerSection.books,
    AppId.chat => QuarkDrawerSection.chat,
    AppId.vault => QuarkDrawerSection.vault,
    _ => null,
  };

  /// The effective opening app id among [grantedApps], preferring [landingApp]
  /// when granted and otherwise falling back to canonical [AppId.all] order.
  static String? effectiveLandingAppId(
    Set<String> grantedApps, {
    String? landingApp,
  }) {
    if (landingApp != null &&
        landingApp.isNotEmpty &&
        grantedApps.contains(landingApp) &&
        sectionForAppId(landingApp) != null) {
      return landingApp;
    }
    for (final id in AppId.all) {
      if (grantedApps.contains(id)) return id;
    }
    return null;
  }

  /// Filters [pinnedApps] to known grantable app ids in [grantedApps],
  /// deduplicating while preserving pin order.
  static List<String> grantedPinnedAppIds(
    Iterable<String> pinnedApps,
    Set<String> grantedApps,
  ) {
    final seen = <String>{};
    return List<String>.unmodifiable([
      for (final id in pinnedApps)
        if (sectionForAppId(id) != null &&
            grantedApps.contains(id) &&
            seen.add(id))
          id,
    ]);
  }

  /// Splits allowed drawer sections into leading [apps] and trailing [moreApps]
  /// (#4662).
  ///
  /// When [pinnedApps] has no granted entries, every allowed section stays in
  /// [AppDrawer.apps] order in [apps] and [moreApps] is empty. Otherwise,
  /// [apps] leads with the effective opening app (when granted) followed by the
  /// granted pinned apps in pin order (without duplicating the opening app), and
  /// [moreApps] holds every remaining allowed section in [AppDrawer.apps]
  /// order.
  static ({List<QuarkDrawerSection> apps, List<QuarkDrawerSection> moreApps})
  splitApps({
    required Set<String> grantedApps,
    String? landingApp,
    Iterable<String> pinnedApps = const [],
  }) {
    final allowed = [
      for (final section in apps)
        if (isSectionAllowed(section, grantedApps)) section,
    ];
    final grantedPins = grantedPinnedAppIds(pinnedApps, grantedApps);
    if (grantedPins.isEmpty) {
      return (apps: allowed, moreApps: const []);
    }

    final effectiveLandingId = effectiveLandingAppId(
      grantedApps,
      landingApp: landingApp,
    );
    final landingSection = effectiveLandingId == null
        ? null
        : sectionForAppId(effectiveLandingId);

    final top = <QuarkDrawerSection>[
      if (landingSection != null && allowed.contains(landingSection))
        landingSection,
      for (final id in grantedPins)
        if (sectionForAppId(id) case final section?
            when allowed.contains(section) && section != landingSection)
          section,
    ];
    final topSet = top.toSet();
    final rest = [
      for (final section in allowed)
        if (!topSet.contains(section)) section,
    ];
    return (apps: top, moreApps: rest);
  }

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
    QuarkDrawerSection.feeds => AppRoutes.feeds,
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

  Future<void> _togglePin(QuarkDrawerSection section, bool pin) async {
    final appId = AppDrawer.appIdForSection(section);
    if (appId == null) return;
    final settings = AppSettings.instance;
    final grantedApps = settings.effectiveApps;
    final previous = List<String>.from(settings.pinnedApps.value);
    final currentGranted = AppDrawer.grantedPinnedAppIds(previous, grantedApps);
    final next = pin
        ? [...currentGranted, if (!currentGranted.contains(appId)) appId]
        : [
            for (final id in currentGranted)
              if (id != appId) id,
          ];
    await settings.setPinnedApps(next);
    try {
      final save = widget.savePinnedApps ?? UsersService.setMyPinnedApps;
      await save(next);
    } catch (e) {
      debugPrint('[app_drawer.dart] Error saving pinned apps: $e');
      await settings.setPinnedApps(previous);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(Errors.message(e, 'save your pinned apps'))),
      );
    }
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
        settings.landingApp,
        settings.pinnedApps,
        settings.drawerMoreAppsExpanded,
        settings.activeHostNotifier,
        _unread,
        _protection,
      ]),
      builder: (context, _) {
        final admin = settings.isAdmin.value;
        final grantedApps = settings.effectiveApps;
        final landingApp = settings.landingApp.value;
        final split = AppDrawer.splitApps(
          grantedApps: grantedApps,
          landingApp: landingApp,
          pinnedApps: settings.pinnedApps.value,
        );
        final grantedPins = AppDrawer.grantedPinnedAppIds(
          settings.pinnedApps.value,
          grantedApps,
        );
        final pinnedSections = <QuarkDrawerSection>{
          for (final id in grantedPins) ?AppDrawer.sectionForAppId(id),
        };
        final effectiveLandingId = AppDrawer.effectiveLandingAppId(
          grantedApps,
          landingApp: landingApp,
        );
        final landingSection = effectiveLandingId == null
            ? null
            : AppDrawer.sectionForAppId(effectiveLandingId);
        final pinnableSections = <QuarkDrawerSection>{
          for (final section in [...split.apps, ...split.moreApps])
            if (AppDrawer.appIdForSection(section) != null &&
                (pinnedSections.isEmpty ||
                    section != landingSection ||
                    pinnedSections.contains(section)))
              section,
        };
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
          apps: split.apps,
          moreApps: split.moreApps,
          moreAppsExpanded: settings.drawerMoreAppsExpanded.value,
          onMoreAppsChanged: settings.setDrawerMoreAppsExpanded,
          pinnedApps: pinnedSections,
          pinnableApps: pinnableSections,
          onPinChanged: _togglePin,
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
