import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/controllers/device_app_setup_config.dart';
import 'package:quark/controllers/calendar_alerts_controller.dart';
import 'package:quark/controllers/chat_alerts_controller.dart';
import 'package:quark/controllers/change_password_controller.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/controllers/jobs_controller.dart';
import 'package:quark/controllers/local_alerts_permission_controller.dart';
import 'package:quark/controllers/morning_summary_controller.dart';
import 'package:quark/controllers/new_recovery_phrase_controller.dart';
import 'package:quark/controllers/notifications_controller.dart';
import 'package:quark/controllers/computer_backup_controller.dart';
import 'package:quark/controllers/computer_backup_status_controller.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/controllers/settings_hub_controller.dart';
import 'package:quark/controllers/totp_controller.dart';
import 'package:quark/controllers/upload_sessions_controller.dart';
import 'package:quark/controllers/vault_autofill_quicktype_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/models/photo_download_format.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/client_thumbnails.dart'
    show canConvertImageToJpeg;
import 'package:quark/services/sbom_service.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark/services/users_service.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/widgets/layout/app_drawer.dart';
import 'package:quark/widgets/settings/exit_demo_card.dart';
import 'package:quark/widgets/settings/settings_hub_groups.dart';
import 'package:quark/widgets/system/health_tab.dart';
import 'package:quark/widgets/system/jobs_tab.dart';
import 'package:quark/widgets/system/maintenance_tab.dart';
import 'package:quark/widgets/system/network_tab.dart';
import 'package:quark/widgets/system/people_tab.dart';
import 'package:quark/widgets/system/storage_tab.dart';
import 'package:quark/widgets/notifications/notification_preferences_card.dart';
import 'package:quark/widgets/settings/calendar_color_setting.dart';
import 'package:quark/widgets/settings/backup_reminder_setting_section.dart';
import 'package:quark/widgets/settings/calendar_alerts_setting_section.dart';
import 'package:quark/widgets/settings/calendar_holidays_setting_section.dart';
import 'package:quark/widgets/settings/chat_alerts_setting_section.dart';
import 'package:quark/widgets/settings/chat_nickname_setting_section.dart';
import 'package:quark/widgets/settings/change_password/change_password_dialog.dart';
import 'package:quark/widgets/settings/landing_app_setting.dart';
import 'package:quark/widgets/settings/pinned_apps_setting.dart';
import 'package:quark/widgets/settings/new_recovery_phrase/new_recovery_phrase_dialog.dart';
import 'package:quark/widgets/settings/kept_albums_setting.dart';
import 'package:quark/widgets/settings/look_back_setting_section.dart';
import 'package:quark/widgets/settings/lyrics_lookup_setting_section.dart';
import 'package:quark/widgets/settings/new_event_reminder_setting_section.dart';
import 'package:quark/widgets/settings/morning_summary_section.dart';
import 'package:quark/widgets/settings/phone_alerts_permission_banner_section.dart';
import 'package:quark/widgets/settings/photo_folders_setting.dart';
import 'package:quark/widgets/settings/computer_backup_section.dart';
import 'package:quark/widgets/settings/computer_backup_status_section.dart';
import 'package:quark/widgets/settings/phone_backup_section.dart';
import 'package:quark/widgets/settings/photo_cache_setting.dart';
import 'package:quark/widgets/settings/settings_about_tab.dart';
import 'package:quark/widgets/settings/network_drive_section.dart';
import 'package:quark/widgets/settings/opds_setup_section.dart';
import 'package:quark/widgets/settings/sessions_section.dart';
import 'package:quark/widgets/settings/share_links_section.dart';
import 'package:quark/widgets/users/activity_section.dart';
import 'package:quark/widgets/settings/settings_account_tab.dart';
import 'package:quark/widgets/settings/settings_appearance_tab.dart';
import 'package:quark/widgets/settings/settings_apps_tab.dart';
import 'package:quark/widgets/settings/settings_device_tab.dart';
import 'package:quark/widgets/settings/settings_notifications_tab.dart';
import 'package:quark/widgets/photo_locations/photo_map_settings.dart';
import 'package:quark/widgets/settings/remote_access_measure_card.dart';
import 'package:quark/widgets/settings/this_phone_card.dart';
import 'package:quark/widgets/settings/this_phone_diagnostics_card.dart';
import 'package:quark/widgets/settings/settings_profile_card.dart';
import 'package:quark/widgets/settings/shared_library_setting.dart';
import 'package:quark/widgets/settings/totp/totp_disable_dialog.dart';
import 'package:quark/widgets/settings/totp/totp_password_prompt_dialog.dart';
import 'package:quark/widgets/settings/totp/totp_section.dart';
import 'package:quark/widgets/settings/vault_autofill_quicktype_setting.dart';
import 'package:quark/widgets/settings/vault_autofill_setting.dart';
import 'package:quark/widgets/users/user_avatar.dart';

/// The commit a `make serve/...` or `make watch/frontend` run was built from.
///
/// Empty in a released build, which is identified by its tag instead. Const
/// because `--dart-define` is a compile-time constant, so a release build
/// drops the branch that reads it.
const gitSha = String.fromEnvironment('GIT_SHA');

/// This app's version, as `--build-name` stamped it, or empty when the build
/// passed none. `flutter build` and `flutter run` define it, the same value
/// the platform bundle carries.
const appBuildName = String.fromEnvironment('FLUTTER_BUILD_NAME');

/// This app's build number, as `--build-number` stamped it, or empty.
const appBuildNumber = String.fromEnvironment('FLUTTER_BUILD_NUMBER');

/// How one build identifies itself — this app's, or the Quark's (#1606).
///
/// Both sit in Settings and a bug report quotes both, so they must not
/// describe the same situation two different ways. The Quark's used to read
/// `dev (untagged)` where the app read `Development build`.
///
/// [version] arrives empty more often than it looks like it would. On this
/// app, `pubspec.yaml` deliberately carries no `version:` — the Makefile
/// derives it from the git tag instead — so nothing is stamped unless the
/// build passed `--build-name`. On the Quark, the `NOSEMVER` sentinel means
/// the same thing.
///
/// Which build the reader is holding decides what identifies it:
///
/// - One built from a tag is that tag, plus a build number when one was
///   stamped — only the iOS release asks App Store Connect for one.
/// - A dev build has no tag on purpose, since something built from a dirty
///   tree reporting a released version is the ambiguity this is meant to
///   remove. It names its commit, the only thing telling it from any other.
String buildVersionLabel({
  required String version,
  String buildNumber = '',
  String sha = '',
}) {
  if (version.isEmpty) {
    return sha.isEmpty
        ? 'Development build — no version stamped'
        : 'Development build ($sha)';
  }
  if (buildNumber.isEmpty) return version;
  return '$version ($buildNumber)';
}

/// The app's own row, which has to name what it is reporting.
///
/// Always prefixed, dev builds included. Both this and the Quark's version
/// render as `Development build (<sha>)` on a developer's machine, from two
/// different commits — the app is whatever the dev server compiled, the Quark
/// whatever binary is running — and two identical-looking lines with
/// different hashes read as the page contradicting itself (#2035). The colon
/// is what lets the prefix sit in front of "Development build" without
/// reading like a bug.
String appVersionLabel({
  required String version,
  required String buildNumber,
  String sha = gitSha,
}) {
  final label = buildVersionLabel(
    version: version,
    buildNumber: buildNumber,
    sha: sha,
  );
  return 'App version: $label';
}

/// The GitHub release a tagged build was cut from, or null when there is no
/// release to link to (#1756).
///
/// A dev build is untagged on purpose, so no release page exists for it: the
/// app says so by stamping no version at all and the Quark by answering with
/// its `NOSEMVER` sentinel. Tags carry the `v` prefix that the Makefile strips
/// out of `--build-name`, so it goes back on whichever form arrives.
String? releaseNotesUrl(String version) {
  final tag = version.trim();
  if (tag.isEmpty || tag == 'NOSEMVER') return null;
  return 'https://github.com/autobutler-org/quark/releases/tag/'
      '${tag.startsWith('v') ? tag : 'v$tag'}';
}

/// The Quark reports a full commit, and the `NOCOMMIT` sentinel when its build
/// carried none. Seven characters is what the rest of the tooling shows.
String shortGitSha(String commit) => (commit.isEmpty || commit == 'NOCOMMIT')
    ? ''
    : commit.substring(0, commit.length.clamp(0, 7));

/// The Settings page (#5166, #5170): one list of sections, each with its own
/// URL (#2350), topped by a summary card and search field. On a phone the list
/// is the page and a section opens from it; on a wide window the list is a
/// sidebar beside the open section.
///
/// **For you** is this device and this account: Appearance (theme, high
/// contrast, left-handed mode, theme color), This device (backend hosts,
/// auto-refresh, phone backup, photo cache, demo mode, and this device's own
/// remote access), Apps and notifications (notifications, Calendar, Photos,
/// Music, and cloud import), and Account (profile, opening app, pinned apps,
/// two-factor, password, recovery phrase, sign out, and deleting the account).
/// **This Quark** is the whole Quark, a page of its own called Quark admin
/// until #5166: People (accounts, groups and requests), Storage (the drives it
/// can see), Health (its live metrics), Jobs (the work on its queue), Network
/// (remote access, connected devices, its name and SSH) and Maintenance (its
/// version, upkeep, beta features and reset). **Help** is About (the app's
/// version, help and terms, the software bill of materials).
///
/// Every **This Quark** section but Jobs is an admin's (#4151, #4152): the
/// router keeps a member out of them, and the list shows a member only Jobs.
///
/// The router passes the [tab] to show and [onTabSelected] to move to
/// another. The page loads one lightweight summary overview up front for the
/// hub's summary card and live status lines rather than fetching every
/// section's data. Each **This Quark** section loads and refreshes itself, and
/// only the one on screen is built, so Health stops polling once the user
/// moves on. The app bar's refresh slot drives the section on screen.
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    this.tab = SettingsTab.device,
    this.onTabSelected,
    this.hubController,
    this.connectionService,
    super.key,
  });

  /// The route page key `/settings` and `/settings/:tab` share, so the page
  /// keeps its state from the list to a section and back.
  static const pageKey = ValueKey<String>('settings');

  /// The section to show. Null is bare `/settings`: the list on a phone, and
  /// the first section beside it on a wide window.
  final SettingsTab? tab;

  /// Called with the section the user picked, or null for back to the list.
  /// Null keeps the page where it is.
  final ValueChanged<SettingsTab?>? onTabSelected;

  /// Optional controller driving the hub's summary and search state. Null
  /// creates one owned by this page; tests may inject a fake.
  final SettingsHubController? hubController;

  /// The connection service a scanned QR code named, for the Network section
  /// (#5660).
  final String? connectionService;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  /// The sections that load themselves, each reached by its key so the app
  /// bar's refresh slot can drive the one on screen.
  final _quarkTabs = {
    for (final tab in const [
      SettingsTab.people,
      SettingsTab.storage,
      SettingsTab.health,
      SettingsTab.jobs,
      SettingsTab.network,
      SettingsTab.maintenance,
    ])
      tab: GlobalKey<AutoRefreshMixin>(),
  };
  final _refreshing = <SettingsTab, bool>{};

  /// Records whether [tab] is refreshing. A section reports from its
  /// initState, in the middle of this page's build, so the change waits for
  /// the frame.
  void _onRefreshingChanged(SettingsTab tab, bool refreshing) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _refreshing[tab] = refreshing);
    });
  }

  bool _highContrast = false;
  bool _demoMode = false;

  GoSbom? _goSbom;
  List<FlutterPackage>? _flutterSbom;
  bool _isLoadingSbom = false;
  String? _sbomError;

  bool _avatarBusy = false;
  String? _avatarError;

  bool _landingAppBusy = false;
  String? _landingAppError;

  bool _pinnedAppsBusy = false;
  String? _pinnedAppsError;

  final _totpController = TotpController();
  final _computersController = ComputerBackupStatusController();
  late final SettingsHubController _hubController =
      widget.hubController ?? SettingsHubController();
  bool get _ownsHubController => widget.hubController == null;

  /// Whether the last section load failed to reach the Quark at all (#1637).
  ///
  /// Page-level rather than per-section: every section talks to the same
  /// Quark, so one unreachable section means they all are, and one banner
  /// explains it once instead of six rows each repeating a socket error. This
  /// page keeps working while disconnected on purpose — host management lives
  /// on it, and it is where the address gets fixed.
  bool _disconnected = false;

  /// Records whether a section's load reached the Quark.
  ///
  /// Pass the thrown object, or null on success. A section that succeeded
  /// proves the Quark is reachable, so success clears the banner even if
  /// another section is still failing for its own reasons.
  void _noteReachability(Object? error) {
    if (!mounted) return;
    final disconnected = error != null && isQuarkUnreachableError(error);
    if (disconnected == _disconnected) return;
    setState(() => _disconnected = disconnected);
  }

  late final Listenable _hubState = Listenable.merge([
    AppSettings.instance.isAdmin,
    AppSettings.instance.apps,
    AppSettings.instance.themeMode,
    AppSettings.instance.highContrast,
    AppSettings.instance.leftHanded,
    AppSettings.instance.replayGainMode,
    AppSettings.instance.musicEqualizer,
    AppSettings.instance.defaultCalendarView,
    AppSettings.instance.refreshInterval,
    AppSettings.instance.photoDownloadFormat,
    AppSettings.instance.removeDownloadLocation,
    AppSettings.instance.removeDownloadCamera,
    AppSettings.instance.themeColor,
    AppSettings.instance.quarkThemeColor,
    AppSettings.instance.userThemeColor,
    AppSettings.instance.sessionTokenNotifier,
    AppSettings.instance.activeHostNotifier,
    AppSettings.instance.userId,
    AppSettings.instance.avatarUpdatedAt,
    AppSettings.instance.shortRecoveryPhrase,
    AppSettings.instance.demoMode,
    _totpController,
    _hubController,
    _computersController,
    JobsController.instance,
    UploadSessionsController.instance,
    ConnectionController.instance,
    NotificationsController.instance,
    VaultAutofillQuickTypeController.instance,
  ]);

  @override
  void initState() {
    super.initState();
    _hubState.addListener(_onHubStateChanged);
    if (VaultAutofillQuickTypeSetting.isSupportedPlatform) {
      unawaited(
        VaultAutofillQuickTypeController.instance.refreshProviderState(),
      );
    }
    _load();
  }

  void _onHubStateChanged() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
      return;
    }
    setState(() {});
  }

  void _load() {
    _highContrast = AppSettings.instance.highContrast.value;
    _demoMode = AppSettings.instance.demoMode.value;
    // Cleared up front so removing the last host retires the banner: with no
    // host every loader below returns early and none would ever clear it.
    _disconnected = false;
    setState(() {});
    _loadSbom();
    if (AppSettings.instance.activeHost != null &&
        AppSettings.instance.sessionToken != null) {
      unawaited(_totpController.loadStatus());
      unawaited(_hubController.load());
      unawaited(_computersController.load());
    } else {
      _hubController.clear();
      _computersController.clear();
    }
  }

  Future<void> _loadSbom() async {
    setState(() {
      _isLoadingSbom = true;
      _sbomError = null;
    });

    GoSbom? nextGoSbom;
    List<FlutterPackage>? nextFlutterSbom;
    final errors = <String>[];

    // The demo has no backend whose packages it could list (#5668).
    final settings = AppSettings.instance;
    if (settings.activeHost != null && !settings.demoMode.value) {
      try {
        nextGoSbom = await SbomService.getGoSbom();
        _noteReachability(null);
      } catch (e) {
        debugPrint('[settings_page.dart] Error: $e');
        // The Go SBOM is the only source here that comes from the Quark, so
        // it is the only one an unreachable Quark explains (#1637).
        errors.add(Errors.message(e, 'load the Go SBOM'));
        _noteReachability(e);
      }
    }

    try {
      nextFlutterSbom = await SbomService.getFlutterSbom();
    } catch (e) {
      debugPrint('[settings_page.dart] Error: $e');
      errors.add(Errors.message(e, 'load the Flutter SBOM'));
    }

    if (!mounted) return;
    setState(() {
      _goSbom = nextGoSbom;
      _flutterSbom = nextFlutterSbom;
      _sbomError = errors.isEmpty ? null : errors.join('\n');
      _isLoadingSbom = false;
    });
  }

  Future<void> _openReleaseNotes(String url) {
    return launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    final settings = AppSettings.instance;
    final hasHost = settings.activeHost != null;
    final isAdmin = settings.isAdmin.value;
    final signedIn = settings.sessionToken != null;
    final disconnected = _disconnected || _hubController.disconnected;
    // Heads every tab, since it explains every "Not connected" row and the
    // address it points at is on This device (#1637). It scrolls with the
    // tab's content: pinned above the tabs, it left a phone almost no room.
    final banner = disconnected
        ? QuarkDisconnectedBanner(onRetry: _load)
        : null;
    final tab = widget.tab;
    final refreshKey = _quarkTabs[tab];
    // A member is shown only the section the router lets them open (#4152).
    // Any other one on screen got past the router's own ask of the Quark,
    // which settles it before [AppSettings.isAdmin] does on a cold start.
    final showQuark = isAdmin || adminRoutes.contains(_routeOf(tab));
    final hostName = settings.activeHostEntry?.name;
    final username = settings.username ?? '';
    final healthSummary = settingsHealthSummary(
      hasHost: hasHost,
      disconnected: disconnected,
      summary: _hubController.summary,
    );
    final userId = settings.userId.value;
    final roleLabel = signedIn ? (isAdmin ? 'Admin' : 'Member') : null;
    final summarySubtitle = [
      ?roleLabel,
      if (hostName != null && hostName.isNotEmpty) hostName,
    ].join(' · ');
    final summaryCard = _demoMode
        ? ExitDemoCard(onExit: _exitDemo)
        : signedIn && username.isNotEmpty
        ? QuarkSettingsSummaryCard(
            username: username,
            subtitle: summarySubtitle.isEmpty ? null : summarySubtitle,
            avatar: userId == null
                ? null
                : UserAvatar(
                    userId: userId,
                    name: username,
                    version: settings.avatarUpdatedAt.value,
                    size: 40,
                  ),
            healthLabel: healthSummary.label,
            healthTone: healthSummary.tone,
            onTapProfile: widget.onTabSelected == null
                ? null
                : () => widget.onTabSelected!(SettingsTab.account),
            onTapHealth: showQuark && widget.onTabSelected != null
                ? () => widget.onTabSelected!(SettingsTab.health)
                : null,
          )
        : null;
    final activeJobs =
        JobsController.instance.runningCount +
        UploadSessionsController.instance.activeCount;
    return PopScope(
      // The system back button on a section returns to the list.
      canPop: tab == null || widget.onTabSelected == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) widget.onTabSelected?.call(null);
      },
      child: QuarkPageScaffold(
        title: 'Settings',
        icon: QuarkIcons.settings_outlined,
        onRefresh: refreshKey == null
            ? null
            : () => refreshKey.currentState?.manualRefresh(),
        isRefreshing: _refreshing[tab] ?? false,
        drawer: const AppDrawer(activeSection: QuarkDrawerSection.settings),
        body: QuarkSettingsHub(
          title: 'Settings',
          groups: settingsHubGroups(
            showQuark: showQuark,
            summary: _hubController.summary,
            themeMode: settings.themeMode.value,
            themeColor: settings.themeColor.value,
            highContrast: _highContrast,
            activeHostName: hostName,
            hasHost: hasHost,
            demoMode: _demoMode,
            quietHoursEnabled:
                NotificationsController.instance.quietHours.enabled,
            username: username,
            signedIn: signedIn,
            shortRecoveryPhrase: settings.shortRecoveryPhrase.value,
            totpEnabled: _totpController.enabled,
            activeJobs: activeJobs,
            connectionMode: ConnectionController.instance.mode,
            appVersion: appBuildName,
            supportsPhoneBackup: PhoneBackupController.instance.isSupported,
            hasComputers: _computersController.computers.isNotEmpty,
            supportsComputerBackup:
                ComputerBackupController.instance.isSupported,
            supportsPhotoCache: !kIsWeb,
            supportsPhoneAlerts:
                CalendarAlertsController.instance.isSupported ||
                MorningSummaryController.instance.isSupported ||
                ChatAlertsController.instance.isSupported,
            supportsAutofill:
                VaultAutofillSetting.isSupportedPlatform ||
                VaultAutofillQuickTypeController.instance.isSupported,
            supportsConnectPhone: kIsWeb,
            canConvertPhotoFormat: canConvertImageToJpeg,
            hasCalendar: settings.hasApp(AppId.calendar),
            hasChat: settings.hasApp(AppId.chat),
            hasFiles: settings.hasApp(AppId.files),
            hasPhotos: settings.hasApp(AppId.photos),
            hasMusic: settings.hasApp(AppId.music),
            hasBooks: settings.hasApp(AppId.books),
            hasVault: settings.hasApp(AppId.vault),
            hasFeeds: settings.hasApp(AppId.feeds),
          ),
          banner: banner,
          header: summaryCard,
          searchQuery: _hubController.searchQuery,
          onSearchChanged: _hubController.setSearchQuery,
          selectedId: tab?.slug,
          onSelect: (id) => widget.onTabSelected?.call(
            SettingsTab.values.firstWhere((tab) => tab.slug == id),
          ),
          onBack: () => widget.onTabSelected?.call(null),
          contentBuilder: (context, id) => switch (SettingsTab.values
              .firstWhere((tab) => tab.slug == id)) {
            SettingsTab.people => PeopleTab(
              key: _quarkTabs[SettingsTab.people],
              onRefreshingChanged: (r) =>
                  _onRefreshingChanged(SettingsTab.people, r),
            ),
            SettingsTab.storage => StorageTab(
              key: _quarkTabs[SettingsTab.storage],
              onRefreshingChanged: (r) =>
                  _onRefreshingChanged(SettingsTab.storage, r),
            ),
            SettingsTab.health => HealthTab(
              key: _quarkTabs[SettingsTab.health],
              onRefreshingChanged: (r) =>
                  _onRefreshingChanged(SettingsTab.health, r),
            ),
            SettingsTab.jobs => JobsTab(
              key: _quarkTabs[SettingsTab.jobs],
              onRefreshingChanged: (r) =>
                  _onRefreshingChanged(SettingsTab.jobs, r),
            ),
            SettingsTab.network => NetworkTab(
              key: _quarkTabs[SettingsTab.network],
              connectionService: widget.connectionService,
              onRefreshingChanged: (r) =>
                  _onRefreshingChanged(SettingsTab.network, r),
            ),
            SettingsTab.maintenance => MaintenanceTab(
              key: _quarkTabs[SettingsTab.maintenance],
              onRefreshingChanged: (r) =>
                  _onRefreshingChanged(SettingsTab.maintenance, r),
            ),
            SettingsTab.appearance => SettingsAppearanceTab(
              header: banner,
              theme: settings.themeMode.value,
              onThemeChanged: _setThemeMode,
              highContrast: _highContrast,
              onHighContrastChanged: _setHighContrast,
              leftHanded: settings.leftHanded.value,
              onLeftHandedChanged: settings.setLeftHanded,
              themeColor: settings.themeColor.value,
              followsQuarkThemeColor:
                  (settings.userThemeColor.value ?? '').isEmpty,
              quarkThemeColor: QuarkThemeColor.parse(
                settings.quarkThemeColor.value,
              ),
              onThemeColorChanged: hasHost && signedIn ? _setThemeColor : null,
              onQuarkThemeColorChanged: hasHost && isAdmin
                  ? _setQuarkThemeColor
                  : null,
            ),
            SettingsTab.device => SettingsDeviceTab(
              header: banner,
              onHostsChanged: _load,
              refreshIntervalSeconds: settings.refreshIntervalSeconds,
              onRefreshIntervalChanged: _setRefreshInterval,
              demoMode: _demoMode,
              onDemoModeChanged: _setDemoMode,
              // Settings are kept per Quark and account, so there is
              // nothing to show signed out (#4162).
              phoneBackup:
                  PhoneBackupController.instance.isSupported &&
                      hasHost &&
                      signedIn
                  ? const PhoneBackupSection()
                  : null,
              // Kept per Quark and account too, so switching either opens
              // the other's settings.
              computerBackup:
                  ComputerBackupController.instance.isSupported &&
                      hasHost &&
                      signedIn
                  ? ComputerBackupSection(
                      key: ValueKey(
                        PhoneBackupController.signedInAccount()?.key,
                      ),
                    )
                  : null,
              computerStatus:
                  hasHost && signedIn && !_computersController.isEmpty
                  ? ComputerBackupStatusSection(
                      controller: _computersController,
                      isOnComputer:
                          ComputerBackupController.instance.isSupported,
                    )
                  : null,
              photoCache: kIsWeb
                  ? null
                  : const Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        PhotoCacheSetting(),
                        SizedBox(height: 24),
                        KeptAlbumsSetting(),
                      ],
                    ),
              // This device's own remote access (#4152), signed in or not:
              // it is the phone's, not the account's.
              thisPhone: hasHost
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const ThisPhoneCard(),
                        // What support asks for when remote access on this
                        // phone misbehaves (#3613).
                        ThisPhoneDiagnosticsCard(
                          appVersion: buildVersionLabel(
                            version: appBuildName,
                            buildNumber: appBuildNumber,
                            sha: gitSha,
                          ),
                        ),
                        // How this device reaches the Quark on the network
                        // it is on, and how fast (#4469). It times requests
                        // to the Quark, so it needs a session.
                        if (signedIn)
                          RemoteAccessMeasureCard(
                            appVersion: buildVersionLabel(
                              version: appBuildName,
                              buildNumber: appBuildNumber,
                              sha: gitSha,
                            ),
                          ),
                      ],
                    )
                  : null,
            ),
            SettingsTab.notifications => SettingsNotificationsTab(
              header: banner,
              // One shared OS notification permission banner for all phone
              // alert features (#5469).
              phoneAlertsPermission:
                  LocalAlertsPermissionController.instance.isSupported &&
                      hasHost &&
                      signedIn
                  ? const PhoneAlertsPermissionBannerSection()
                  : null,
              // The phone's own calendar alerts belong to this device (#4845).
              calendarAlerts:
                  CalendarAlertsController.instance.isSupported &&
                      hasHost &&
                      signedIn &&
                      settings.hasApp(AppId.calendar)
                  ? const CalendarAlertsSettingSection(
                      showPermissionStatus: false,
                      embedded: true,
                    )
                  : null,
              // An alert this phone shows each morning (#4852), mobile only.
              morningSummary:
                  MorningSummaryController.instance.isSupported &&
                      hasHost &&
                      signedIn &&
                      settings.hasApp(AppId.calendar)
                  ? const MorningSummarySection(
                      showPermissionStatus: false,
                      embedded: true,
                    )
                  : null,
              // Backup is per Quark and account, so its reminder is too
              // (#5572).
              backupReminder:
                  PhoneBackupController.instance.isSupported &&
                      hasHost &&
                      signedIn
                  ? const BackupReminderSettingSection()
                  : null,
              // Account-wide Chat Do Not Disturb works on every platform;
              // phone-only alert copy appears only on iOS and Android (#5469).
              chatAlerts: hasHost && signedIn && settings.hasApp(AppId.chat)
                  ? const ChatAlertsSettingSection(showPermissionStatus: false)
                  : null,
              // Every signed-in account configures bell notifications for its
              // granted apps; admin operational alerts stay hidden for
              // non-admins (#3717, #5469).
              notifications: hasHost && signedIn
                  ? NotificationPreferencesCard(
                      controller: NotificationsController.instance,
                      isAdmin: isAdmin,
                      hasCalendar: settings.hasApp(AppId.calendar),
                      hasFeeds: settings.hasApp(AppId.feeds),
                      hasPhotos: settings.hasApp(AppId.photos),
                    )
                  : null,
            ),
            SettingsTab.apps => SettingsAppsTab(
              header: banner,
              landingApp: hasHost && signedIn
                  ? ListenableBuilder(
                      listenable: Listenable.merge([
                        AppSettings.instance.apps,
                        AppSettings.instance.landingApp,
                      ]),
                      builder: (context, _) {
                        final selectedId =
                            AppSettings.instance.landingApp.value;
                        return LandingAppSetting(
                          availableApps: GrantableApp.fromIds(
                            AppSettings.instance.selectableApps,
                          ),
                          selected: selectedId == null
                              ? null
                              : GrantableApp.byId(selectedId),
                          isBusy: _landingAppBusy,
                          error: _landingAppError,
                          onChanged: _setLandingApp,
                        );
                      },
                    )
                  : null,
              pinnedApps: hasHost && signedIn
                  ? ListenableBuilder(
                      listenable: Listenable.merge([
                        AppSettings.instance.apps,
                        AppSettings.instance.landingApp,
                        AppSettings.instance.pinnedApps,
                      ]),
                      builder: (context, _) {
                        final available = GrantableApp.fromIds(
                          AppSettings.instance.selectableApps,
                        );
                        final landingId = AppSettings.instance.landingApp.value;
                        final pinned = [
                          for (final id
                              in AppSettings.instance.pinnedApps.value)
                            if (GrantableApp.byId(id) case final app?
                                when available.contains(app))
                              app,
                        ];
                        return PinnedAppsSetting(
                          availableApps: available,
                          pinnedApps: pinned,
                          landingApp: landingId == null
                              ? null
                              : GrantableApp.byId(landingId),
                          isBusy: _pinnedAppsBusy,
                          error: _pinnedAppsError,
                          onChanged: _setPinnedApps,
                        );
                      },
                    )
                  : null,
              defaultCalendarView: settings.defaultCalendarView.value,
              onDefaultCalendarViewChanged: settings.hasApp(AppId.calendar)
                  ? settings.setDefaultCalendarView
                  : null,
              // A new event's reminder belongs to the account (#4850).
              newEventReminders:
                  hasHost && signedIn && settings.hasApp(AppId.calendar)
                  ? const NewEventReminderSettingSection()
                  : null,
              // The calendar color belongs to the account (#4838).
              calendarColor:
                  hasHost && signedIn && settings.hasApp(AppId.calendar)
                  ? const CalendarColorSetting()
                  : null,
              // Household public holidays selection and personal visibility
              // toggle (#4887).
              calendarHolidays:
                  hasHost && signedIn && settings.hasApp(AppId.calendar)
                  ? const CalendarHolidaysSettingSection()
                  : null,
              photoDownloadFormat: settings.photoDownloadFormat.value,
              // Only a device that can convert HEIC acts on the choice.
              onPhotoDownloadFormatChanged:
                  canConvertImageToJpeg && settings.hasApp(AppId.photos)
                  ? _setPhotoDownloadFormat
                  : null,
              downloadPrivacy: settings.hasApp(AppId.photos)
                  ? DownloadPrivacySetting(
                      removeLocation: settings.removeDownloadLocation.value,
                      removeCamera: settings.removeDownloadCamera.value,
                      onRemoveLocationChanged: (on) => _savePersonalSetting(
                        SettingsService.setMyRemoveDownloadLocation(on),
                      ),
                      onRemoveCameraChanged: (on) => _savePersonalSetting(
                        SettingsService.setMyRemoveDownloadCamera(on),
                      ),
                    )
                  : null,
              // Photo folders belong to the account (#4172).
              photoFolders: hasHost && signedIn && settings.hasApp(AppId.photos)
                  ? const PhotoFoldersSetting()
                  : null,
              // The look-back belongs to the account (#3497).
              lookBack: hasHost && signedIn && settings.hasApp(AppId.photos)
                  ? const LookBackSettingSection()
                  : null,
              // The shared library is the Quark's, so an admin's (#4181).
              sharedLibrary:
                  hasHost &&
                      signedIn &&
                      isAdmin &&
                      settings.hasApp(AppId.photos)
                  ? SharedLibrarySetting(
                      onChanged:
                          PhoneBackupController.instance.refreshSharedLibrary,
                    )
                  : null,
              // The photo map follows the account (#4277), linking admins
              // directly to Offline map management in Maintenance (#5470).
              photoMap: hasHost && signedIn && settings.hasApp(AppId.photos)
                  ? PhotoMapSettings(
                      onManageOfflineMap: isAdmin
                          ? () => widget.onTabSelected != null
                                ? widget.onTabSelected!(SettingsTab.maintenance)
                                : context.go(
                                    AppRoutes.settingsTab(
                                      SettingsTab.maintenance,
                                    ),
                                  )
                          : null,
                    )
                  : null,
              // Leveling belongs to this device, signed in or not (#4765).
              musicLeveling: settings.hasApp(AppId.music)
                  ? ReplayGainSetting(
                      mode: settings.replayGainMode.value,
                      onChanged: settings.setReplayGainMode,
                    )
                  : null,
              // The equalizer belongs to the account on this device (#4766).
              // The web's engine has a limiter; native libmpv has none yet.
              musicEqualizer:
                  hasHost && signedIn && settings.hasApp(AppId.music)
                  ? MusicEqualizerSetting(
                      settings: settings.musicEqualizer.value,
                      hasLimiter: kIsWeb,
                      onChanged: settings.setMusicEqualizer,
                    )
                  : null,
              // Whether lyrics may be looked up online is the household's
              // call, so an admin's. Off until one turns it on.
              lyricsLookup:
                  hasHost && signedIn && isAdmin && settings.hasApp(AppId.music)
                  ? const LyricsLookupSettingSection()
                  : null,
              musicApps: hasHost && signedIn && settings.hasApp(AppId.music)
                  ? const OpdsSetupSection(
                      config: DeviceAppSetupConfig.musicApps,
                    )
                  : null,
              readingApps: hasHost && signedIn && settings.hasApp(AppId.books)
                  ? const OpdsSetupSection()
                  : null,
              networkDrive: hasHost && signedIn && settings.hasApp(AppId.files)
                  ? NetworkDriveSection(isAdmin: isAdmin)
                  : null,
              // Password autofill service chooser on Android (#3600) and
              // opt-in QuickType login suggestions on iOS (#3599).
              vaultAutofill: !settings.hasApp(AppId.vault)
                  ? null
                  : VaultAutofillSetting.isSupportedPlatform
                  ? const VaultAutofillSetting()
                  : VaultAutofillQuickTypeController.instance.isSupported &&
                        hasHost &&
                        signedIn
                  ? const VaultAutofillQuickTypeSetting()
                  : null,
              onImportCloud: hasHost && signedIn
                  ? () => context.push(AppRoutes.cloudImport)
                  : null,
              onOpenGoogleDriveImport: hasHost && signedIn
                  ? () => context.push(AppRoutes.googleDriveImport)
                  : null,
            ),
            SettingsTab.account => ValueListenableBuilder<bool>(
              valueListenable: settings.shortRecoveryPhrase,
              builder: (context, shortRecoveryPhrase, _) => SettingsAccountTab(
                header: banner,
                shortRecoveryPhrase: shortRecoveryPhrase,
                onConnectPhone: kIsWeb
                    ? () => context.push(AppRoutes.connectPhone)
                    : null,
                onNewRecoveryPhrase: _newRecoveryPhrase,
                profile: ListenableBuilder(
                  listenable: Listenable.merge([
                    AppSettings.instance.userId,
                    AppSettings.instance.avatarUpdatedAt,
                  ]),
                  builder: (context, _) => SettingsProfileCard(
                    userId: AppSettings.instance.userId.value,
                    username: AppSettings.instance.username ?? '',
                    roleLabel: isAdmin ? 'Admin' : 'Member',
                    avatarVersion: AppSettings.instance.avatarUpdatedAt.value,
                    isBusy: _avatarBusy,
                    error: _avatarError,
                    onPick: _pickAvatar,
                    onRemove: _removeAvatar,
                    onSignOut: _signOut,
                  ),
                ),
                chatNickname: hasHost && signedIn && settings.hasApp(AppId.chat)
                    ? const ChatNicknameSettingSection()
                    : null,
                signedIn: AppSettings.instance.sessionToken != null,
                isAdmin: isAdmin,
                twoFactor: hasHost && settings.sessionToken != null
                    ? ListenableBuilder(
                        listenable: _totpController,
                        builder: (context, _) => TotpSection(
                          enabled: _totpController.enabled,
                          isLoading: _totpController.isLoadingStatus,
                          error: _totpController.statusError,
                          onRetry: _totpController.loadStatus,
                          onSetup: _setupTotp,
                          onDisable: _disableTotp,
                        ),
                      )
                    : null,
                onSignOut: _signOut,
                onChangePassword: _changePassword,
                sessions: SessionsSection(
                  onSignedOut: () => context.go(AppRoutes.login),
                ),
                shareLinks: hasHost && signedIn
                    ? const ShareLinksSection()
                    : null,
                activity: hasHost && signedIn
                    ? const QuarkSection(
                        title: 'Account activity',
                        child: ActivitySection(),
                      )
                    : null,
                onOpenAccountAndData: () =>
                    context.push(AppRoutes.accountAndData),
                onOpenUsers: () =>
                    context.go(AppRoutes.settingsTab(SettingsTab.people)),
              ),
            ),
            SettingsTab.about => SettingsAboutTab(
              header: banner,
              // Distinct from the Quark's own version: a bug report names
              // both (#1606).
              appVersion: appVersionLabel(
                version: appBuildName,
                buildNumber: appBuildNumber,
              ),
              appReleaseUrl: releaseNotesUrl(appBuildName),
              onOpenReleaseNotes: _openReleaseNotes,
              onOpenTerms: () => context.push(AppRoutes.terms),
              onOpenPrivacy: () => context.push(AppRoutes.privacy),
              onOpenApiExplorer: () => context.push(AppRoutes.apiExplorer),
              isLoadingSbom: _isLoadingSbom,
              sbomError: _sbomError,
              flutterSbom: _flutterSbom,
              goSbom: _goSbom,
            ),
          },
        ),
      ),
    );
  }

  static String? _routeOf(SettingsTab? tab) =>
      tab == null ? null : AppRoutes.settingsTab(tab);

  Future<void> _setHighContrast(bool enabled) async {
    setState(() => _highContrast = enabled);
    await AppSettings.instance.setHighContrast(enabled);
  }

  Future<void> _setThemeMode(ThemeMode mode) =>
      _savePersonalSetting(SettingsService.setMyThemeMode(mode));

  Future<void> _setRefreshInterval(int seconds) => _savePersonalSetting(
    SettingsService.setMyRefreshIntervalSeconds(seconds),
  );

  Future<void> _setPhotoDownloadFormat(PhotoDownloadFormat format) =>
      _savePersonalSetting(SettingsService.setMyPhotoDownloadFormat(format));

  /// Awaits [save], a preference that follows the account (#1914). A failed
  /// save to the account is shown; the change stays on this device.
  Future<void> _savePersonalSetting(Future<void> save) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await save;
    } catch (e) {
      debugPrint('[settings_page.dart] Error saving a setting: $e');
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(Errors.message(e, 'save your settings'))),
      );
    }
  }

  Future<void> _setDemoMode(bool enabled) async {
    setState(() => _demoMode = enabled);
    await AppSettings.instance.setDemoMode(enabled);
  }

  /// Ends the demo for sign-in, or for the saved Quark when there is a session.
  Future<void> _exitDemo() async {
    // Held first: ending the demo rebuilds the pages from scratch.
    final router = GoRouter.of(context);
    await _setDemoMode(false);
    router.go(AppRoutes.login);
  }

  /// Saves the user's own theme color, empty to follow the Quark's.
  Future<void> _setThemeColor(String themeColor) => _saveThemeColor(
    themeColor,
    apply: AppSettings.instance.setUserThemeColor,
    save: SettingsService.setMyThemeColor,
    action: 'save your theme color',
  );

  /// Saves the Quark's default theme color, as an admin.
  Future<void> _setQuarkThemeColor(String themeColor) => _saveThemeColor(
    themeColor,
    apply: AppSettings.instance.setQuarkThemeColor,
    save: SettingsService.setQuarkThemeColor,
    action: "save this Quark's theme color",
  );

  /// Applies [themeColor] at once and saves it, putting the theme color back as
  /// it was if the Quark refuses.
  Future<void> _saveThemeColor(
    String themeColor, {
    required Future<void> Function(String?) apply,
    required Future<void> Function(String) save,
    required String action,
  }) async {
    final messenger = ScaffoldMessenger.of(context);
    final restore = AppSettings.instance.snapshotThemeColor();
    await apply(themeColor);
    try {
      await save(themeColor);
    } catch (e) {
      debugPrint('[settings_page.dart] Error saving theme color: $e');
      await restore();
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text(Errors.message(e, action))),
      );
    }
  }

  Future<void> _setLandingApp(GrantableApp? app) async {
    setState(() {
      _landingAppBusy = true;
      _landingAppError = null;
    });
    String? error;
    try {
      await UsersService.setMyLandingApp(app?.id);
    } catch (e) {
      error = Errors.message(e, 'save the app Quark opens on');
    }
    if (!mounted) return;
    setState(() {
      _landingAppBusy = false;
      _landingAppError = error;
    });
  }

  Future<void> _setPinnedApps(List<GrantableApp> apps) async {
    final settings = AppSettings.instance;
    final previous = List<String>.from(settings.pinnedApps.value);
    final nextIds = [for (final app in apps) app.id];
    setState(() {
      _pinnedAppsBusy = true;
      _pinnedAppsError = null;
    });
    await settings.setPinnedApps(nextIds);
    String? error;
    try {
      await UsersService.setMyPinnedApps(nextIds);
    } catch (e) {
      await settings.setPinnedApps(previous);
      error = Errors.message(e, 'save your pinned apps');
    }
    if (!mounted) return;
    setState(() {
      _pinnedAppsBusy = false;
      _pinnedAppsError = error;
    });
  }

  /// Picks an image and uploads it as the user's profile picture, streaming
  /// it off the device rather than reading it into memory.
  Future<void> _pickAvatar() async {
    final file = await FilePicker.pickFile(type: FileType.image);
    if (file == null || !mounted) return;
    await _changeAvatar('change your picture', () async {
      // A platform that can't say how long the file is gets it read whole;
      // a multipart upload has to declare its length up front.
      final length = await file.length();
      final whole = length == null ? await file.readAsBytes() : null;
      await UsersService.setAvatar(
        bytes: whole == null ? file.readAsByteStream() : Stream.value(whole),
        length: length ?? whole!.length,
        filename: file.name,
      );
    });
  }

  Future<void> _removeAvatar() =>
      _changeAvatar('remove your picture', UsersService.removeAvatar);

  /// Runs [change] with the Profile card busy, and shows why it failed.
  Future<void> _changeAvatar(
    String action,
    Future<void> Function() change,
  ) async {
    setState(() {
      _avatarBusy = true;
      _avatarError = null;
    });
    String? error;
    try {
      await change();
    } catch (e) {
      error = Errors.avatar(e, action);
    }
    if (!mounted) return;
    setState(() {
      _avatarBusy = false;
      _avatarError = error;
    });
  }

  /// Shows the change-password dialog (#3022), which stays up while the
  /// change runs and closes only once it has gone through.
  Future<void> _changePassword() async {
    final messenger = ScaffoldMessenger.of(context);
    final controller = ChangePasswordController();
    final changed = await showDialog<bool>(
      context: context,
      // A stray tap outside must not drop three typed passwords.
      barrierDismissible: false,
      builder: (ctx) => ListenableBuilder(
        listenable: controller,
        builder: (ctx, _) => ChangePasswordDialog(
          isWorking: controller.isWorking,
          error: controller.error,
          onCancel: () => Navigator.of(ctx).pop(),
          onSubmit: (currentPassword, newPassword) async {
            final ok = await controller.changePassword(
              currentPassword: currentPassword,
              newPassword: newPassword,
            );
            if (ok && ctx.mounted) Navigator.of(ctx).pop(true);
          },
        ),
      ),
    );
    controller.dispose();
    if (changed == true) {
      messenger.showSnackBar(const SnackBar(content: Text('Password changed')));
    }
  }

  /// Shows the TOTP setup flow (#1341): current password confirmation, then QR
  /// code / manual setup key and 6-digit authenticator verification.
  Future<void> _setupTotp() async {
    final messenger = ScaffoldMessenger.of(context);
    _totpController.clearDialogState();
    final enabled = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => ListenableBuilder(
        listenable: _totpController,
        builder: (ctx, _) {
          final setup = _totpController.setupData;
          if (setup == null) {
            return TotpPasswordPromptDialog(
              isWorking: _totpController.isWorking,
              error: _totpController.dialogError,
              onCancel: () => Navigator.of(ctx).pop(),
              onSubmit: (password) =>
                  _totpController.startSetup(password: password),
            );
          }
          return QuarkTotpSetupDialog(
            otpauthUri: setup.otpauthUri,
            secret: setup.secret,
            isWorking: _totpController.isWorking,
            error: _totpController.dialogError,
            onCopySecret: (text) =>
                copyToClipboard(ctx, text, message: 'Setup key copied'),
            copyUnavailableReason: clipboardUnavailableReason,
            onCancel: () => Navigator.of(ctx).pop(),
            onVerify: (code) async {
              final ok = await _totpController.verifySetup(code: code);
              if (ok && ctx.mounted) Navigator.of(ctx).pop(true);
            },
          );
        },
      ),
    );
    _totpController.clearDialogState();
    if (enabled == true) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Two-factor authentication enabled')),
      );
    }
  }

  /// Shows the TOTP disable confirmation dialog (#1341), requiring the current
  /// password and a valid 6-digit authenticator code.
  Future<void> _disableTotp() async {
    final messenger = ScaffoldMessenger.of(context);
    _totpController.clearDialogState();
    final disabled = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => ListenableBuilder(
        listenable: _totpController,
        builder: (ctx, _) => TotpDisableDialog(
          isWorking: _totpController.isWorking,
          error: _totpController.dialogError,
          onCancel: () => Navigator.of(ctx).pop(),
          onSubmit: (password, code) async {
            final ok = await _totpController.disable(
              password: password,
              code: code,
            );
            if (ok && ctx.mounted) Navigator.of(ctx).pop(true);
          },
        ),
      ),
    );
    _totpController.clearDialogState();
    if (disabled == true) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Two-factor authentication disabled')),
      );
    }
  }

  /// Shows the new-recovery-phrase dialog (#3183, #5225): the password, then the
  /// new phrase once, which stays up until its saving is acknowledged.
  Future<void> _newRecoveryPhrase() async {
    final controller = NewRecoveryPhraseController();
    await showDialog<void>(
      context: context,
      // A stray tap outside must not drop a phrase that is never shown again.
      barrierDismissible: false,
      builder: (ctx) => ListenableBuilder(
        listenable: controller,
        builder: (ctx, _) => NewRecoveryPhraseDialog(
          username: AppSettings.instance.username,
          isWorking: controller.isWorking,
          error: controller.error,
          phrase: controller.phrase,
          onSubmit: controller.rotate,
          onCancel: () => Navigator.of(ctx).pop(),
          onDone: () => Navigator.of(ctx).pop(),
        ),
      ),
    );
    controller.dispose();
  }

  Future<void> _signOut() async {
    final confirmed = await confirmAction(
      context,
      title: 'Sign out',
      message: 'Are you sure you want to sign out?',
      confirmLabel: 'Sign out',
    );
    if (confirmed != true || !mounted) return;
    await AuthService.logout();
    if (!mounted) return;
    if (mounted) context.go(AppRoutes.login);
  }

  @override
  void dispose() {
    _hubState.removeListener(_onHubStateChanged);
    if (_ownsHubController) _hubController.dispose();
    _totpController.dispose();
    _computersController.dispose();
    super.dispose();
  }
}
