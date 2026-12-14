import 'package:material_ui/material_ui.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/widgets/layout/app_drawer.dart';
import 'package:quark/widgets/system/health_tab.dart';
import 'package:quark/widgets/system/jobs_tab.dart';
import 'package:quark/widgets/system/maintenance_tab.dart';
import 'package:quark/widgets/system/network_tab.dart';
import 'package:quark/widgets/system/people_tab.dart';
import 'package:quark/widgets/system/storage_tab.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Quark admin page (#2351, called System until #4213): the whole Quark,
/// in six tabs, under one line saying so (`admin_household_note`). **Health** has its
/// live metrics, **People** the accounts, groups and requests (#4152, the
/// Users page before), **Storage** the drives it can see, **Network** its
/// remote access, connected devices, name and SSH, **Maintenance** its
/// version, upkeep, beta features and reset (both from Settings, #4152), and
/// **Jobs** the work on its queue.
///
/// Every tab but Jobs is an admin's (#4151, #4152): the router keeps a member
/// out of them, and this page shows a member only the Jobs tab.
///
/// Each tab has its own URL: the router passes the [tab] to show and
/// [onTabSelected] to move to another. Each tab loads and refreshes itself,
/// and only the one on screen is built, so Health stops polling once the
/// user moves to another tab. The app bar's refresh slot drives the tab on
/// screen.
class AdminPage extends StatefulWidget {
  const AdminPage({this.tab = AdminTab.health, this.onTabSelected, super.key});

  /// The tab to show.
  final AdminTab tab;

  /// Called with the tab the user picked. Null keeps the choice in the view.
  final ValueChanged<AdminTab>? onTabSelected;

  @override
  State<AdminPage> createState() => _AdminPageState();
}

class _AdminPageState extends State<AdminPage> {
  final _tabs = {
    for (final tab in AdminTab.values) tab: GlobalKey<AutoRefreshMixin>(),
  };
  final _refreshing = <AdminTab, bool>{};

  /// Records whether [tab] is refreshing. A tab reports from its initState,
  /// in the middle of this page's build, so the change waits for the frame.
  void _onRefreshingChanged(AdminTab tab, bool refreshing) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _refreshing[tab] = refreshing);
    });
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: AppSettings.instance.isAdmin,
      builder: (context, isAdmin, _) {
        // A member is shown only the tab the router lets them open (#4152).
        // Any other tab on screen got past the router's own ask of the Quark,
        // which settles it before [AppSettings.isAdmin] does on a cold start.
        final shown = isAdmin || widget.tab != AdminTab.jobs
            ? AdminTab.values
            : const [AdminTab.jobs];
        final tabs = {
          AdminTab.health: QuarkTab(
            label: 'Health',
            child: HealthTab(
              key: _tabs[AdminTab.health],
              onRefreshingChanged: (r) =>
                  _onRefreshingChanged(AdminTab.health, r),
            ),
          ),
          AdminTab.people: QuarkTab(
            label: 'People',
            child: PeopleTab(
              key: _tabs[AdminTab.people],
              onRefreshingChanged: (r) =>
                  _onRefreshingChanged(AdminTab.people, r),
            ),
          ),
          AdminTab.storage: QuarkTab(
            label: 'Storage',
            child: StorageTab(
              key: _tabs[AdminTab.storage],
              onRefreshingChanged: (r) =>
                  _onRefreshingChanged(AdminTab.storage, r),
            ),
          ),
          AdminTab.network: QuarkTab(
            label: 'Network',
            child: NetworkTab(
              key: _tabs[AdminTab.network],
              onRefreshingChanged: (r) =>
                  _onRefreshingChanged(AdminTab.network, r),
            ),
          ),
          AdminTab.maintenance: QuarkTab(
            label: 'Maintenance',
            child: MaintenanceTab(
              key: _tabs[AdminTab.maintenance],
              onRefreshingChanged: (r) =>
                  _onRefreshingChanged(AdminTab.maintenance, r),
            ),
          ),
          AdminTab.jobs: QuarkTab(
            label: 'Jobs',
            child: JobsTab(
              key: _tabs[AdminTab.jobs],
              onRefreshingChanged: (r) =>
                  _onRefreshingChanged(AdminTab.jobs, r),
            ),
          ),
        };
        return QuarkPageScaffold(
          title: 'Quark admin',
          icon: QuarkIcons.admin_panel_settings_outlined,
          onRefresh: () => _tabs[widget.tab]!.currentState?.manualRefresh(),
          isRefreshing: _refreshing[widget.tab] ?? false,

          drawer: const AppDrawer(activeSection: QuarkDrawerSection.admin),
          body: Column(
            children: [
              const QuarkInfoNote(
                key: ValueKey('admin_household_note'),
                text:
                    'Everything here changes the Quark for the whole '
                    'household. Your own settings are under Settings.',
              ),
              Expanded(
                child: QuarkTabView(
                  selectedIndex: shown.indexOf(widget.tab),
                  onTabSelected: widget.onTabSelected == null
                      ? null
                      : (index) => widget.onTabSelected!(shown[index]),
                  tabs: [for (final tab in shown) tabs[tab]!],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
