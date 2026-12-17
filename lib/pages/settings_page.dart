import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/controllers/calendar_alerts_controller.dart';
import 'package:quark/controllers/change_password_controller.dart';
import 'package:quark/controllers/morning_summary_controller.dart';
import 'package:quark/controllers/new_recovery_phrase_controller.dart';
import 'package:quark/controllers/notifications_controller.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/controllers/totp_controller.dart';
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
import 'package:quark/widgets/layout/app_drawer.dart';
import 'package:quark/widgets/notifications/notification_preferences_card.dart';
import 'package:quark/widgets/settings/calendar_color_setting.dart';
import 'package:quark/widgets/settings/calendar_alerts_setting_section.dart';
import 'package:quark/widgets/settings/change_password/change_password_dialog.dart';
import 'package:quark/widgets/settings/landing_app_setting.dart';
import 'package:quark/widgets/settings/pinned_apps_setting.dart';
import 'package:quark/widgets/settings/new_recovery_phrase/new_recovery_phrase_dialog.dart';
import 'package:quark/widgets/settings/kept_albums_setting.dart';
import 'package:quark/widgets/settings/look_back_setting_section.dart';
import 'package:quark/widgets/settings/new_event_reminder_setting_section.dart';
import 'package:quark/widgets/settings/morning_summary_section.dart';
import 'package:quark/widgets/settings/photo_folders_setting.dart';
import 'package:quark/widgets/settings/phone_backup_section.dart';
import 'package:quark/widgets/settings/photo_cache_setting.dart';
import 'package:quark/widgets/settings/settings_about_tab.dart';
import 'package:quark/widgets/settings/sessions_section.dart';
import 'package:quark/widgets/settings/settings_account_tab.dart';
import 'package:quark/widgets/photo_locations/photo_map_settings.dart';
import 'package:quark/widgets/settings/settings_general_tab.dart';
import 'package:quark/widgets/settings/this_phone_card.dart';
import 'package:quark/widgets/settings/this_phone_diagnostics_card.dart';
import 'package:quark/widgets/settings/settings_profile_card.dart';
import 'package:quark/widgets/settings/totp/totp_disable_dialog.dart';
import 'package:quark/widgets/settings/totp/totp_password_prompt_dialog.dart';
import 'package:quark/widgets/settings/totp/totp_section.dart';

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

/// The Settings page, this device and this account, in tabs that each have
/// their own URL (#2350): General (backend hosts, theme, auto-refresh, demo
/// mode, a link to the drives, and this device's own remote access), Account
/// (sign out, then deleting the account) and About (the app's version, help
/// and terms, the software bill of materials). What belongs to the whole
/// Quark, its network, its upkeep and its people, is on Quark admin (#4152, #4213).
///
/// The router passes the [tab] to show and [onTabSelected] to move to
/// another. The page loads every tab's data up front, so one unreachable
/// Quark raises one banner above the tabs whichever is showing.
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    this.tab = SettingsTab.general,
    this.onTabSelected,
    super.key,
  });

  /// The tab to show.
  final SettingsTab tab;

  /// Called with the tab the user picked. Null keeps the choice in the view.
  final ValueChanged<SettingsTab>? onTabSelected;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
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

  /// Everything the theme controls show: the mode the app bar toggle also
  /// changes (#2053), and the theme color pickers' state (#2740). The
  /// left-handed switch (#1812), music volume leveling (#4765), the view
  /// Calendar opens on (#2521) and the
  /// auto-refresh interval, what a HEIC photo downloads as (#4188) and what a
  /// downloaded photo loses (#4496), which follow the account (#1914), ride
  /// along.
  final Listenable _themeColors = Listenable.merge([
    AppSettings.instance.themeMode,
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
  ]);

  @override
  void initState() {
    super.initState();
    // Admin-only actions appear and disappear as the Quark reports the role.
    AppSettings.instance.isAdmin.addListener(_onAdminChanged);
    // The theme controls follow the theme as it is fetched, saved and toggled.
    _themeColors.addListener(_onAdminChanged);
    _load();
  }

  void _onAdminChanged() {
    if (mounted) setState(() {});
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

    if (AppSettings.instance.activeHost != null) {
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
    // Heads every tab, since it explains every "Not connected" row and the
    // address it points at is on General (#1637). It scrolls with the tab's
    // content: pinned above the tabs, it left a phone almost no room.
    final banner = _disconnected
        ? QuarkDisconnectedBanner(onRetry: _load)
        : null;
    return QuarkPageScaffold(
      title: 'Settings',
      icon: QuarkIcons.settings_outlined,

      drawer: const AppDrawer(activeSection: QuarkDrawerSection.settings),
      body: QuarkTabView(
        selectedIndex: widget.tab.index,
        onTabSelected: widget.onTabSelected == null
            ? null
            : (index) => widget.onTabSelected!(SettingsTab.values[index]),
        tabs: [
          QuarkTab(
            label: 'General',
            child: SettingsGeneralTab(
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
              onThemeColorChanged: hasHost && settings.sessionToken != null
                  ? _setThemeColor
                  : null,
              onQuarkThemeColorChanged: hasHost && isAdmin
                  ? _setQuarkThemeColor
                  : null,
              // The photo map follows the account (#4277), so it is not
              // offered signed out.
              photoMap: hasHost && settings.sessionToken != null
                  ? const PhotoMapSettings()
                  : null,
              defaultCalendarView: settings.defaultCalendarView.value,
              onDefaultCalendarViewChanged: settings.setDefaultCalendarView,
              // A new event's reminder belongs to the account (#4850).
              newEventReminders: hasHost && settings.sessionToken != null
                  ? const NewEventReminderSettingSection()
                  : null,
              // An alert this phone shows (#4852), so iOS and Android only.
              morningSummary:
                  MorningSummaryController.instance.isSupported &&
                      hasHost &&
                      settings.sessionToken != null
                  ? const MorningSummarySection()
                  : null,
              // The calendar color belongs to the account (#4838).
              calendarColor: hasHost && settings.sessionToken != null
                  ? const CalendarColorSetting()
                  : null,
              // The phone's own calendar alerts belong to this device, and
              // there is nothing to alert about signed out (#4845).
              calendarAlerts:
                  CalendarAlertsController.instance.isSupported &&
                      hasHost &&
                      settings.sessionToken != null
                  ? const CalendarAlertsSettingSection()
                  : null,
              // Every signed-in account can configure feed notifications and quiet
              // hours; admin-only backup reminders stay hidden for non-admins (#3717).
              notifications: hasHost && settings.sessionToken != null
                  ? NotificationPreferencesCard(
                      controller: NotificationsController.instance,
                      isAdmin: isAdmin,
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
              photoDownloadFormat: settings.photoDownloadFormat.value,
              // Only a device that can convert HEIC acts on the choice.
              onPhotoDownloadFormatChanged: canConvertImageToJpeg
                  ? _setPhotoDownloadFormat
                  : null,
              downloadPrivacy: DownloadPrivacySetting(
                removeLocation: settings.removeDownloadLocation.value,
                removeCamera: settings.removeDownloadCamera.value,
                onRemoveLocationChanged: (on) => _savePersonalSetting(
                  SettingsService.setMyRemoveDownloadLocation(on),
                ),
                onRemoveCameraChanged: (on) => _savePersonalSetting(
                  SettingsService.setMyRemoveDownloadCamera(on),
                ),
              ),
              // Leveling belongs to this device, signed in or not (#4765).
              musicLeveling: ReplayGainSetting(
                mode: settings.replayGainMode.value,
                onChanged: settings.setReplayGainMode,
              ),
              // The equalizer belongs to the account on this device (#4766).
              // The web's engine has a limiter; native libmpv has none yet.
              musicEqualizer: hasHost && settings.sessionToken != null
                  ? MusicEqualizerSetting(
                      settings: settings.musicEqualizer.value,
                      hasLimiter: kIsWeb,
                      onChanged: settings.setMusicEqualizer,
                    )
                  : null,
              // Photo folders belong to the account (#4172).
              photoFolders: hasHost && settings.sessionToken != null
                  ? const PhotoFoldersSetting()
                  : null,
              // The look-back belongs to the account (#3497).
              lookBack: hasHost && settings.sessionToken != null
                  ? const LookBackSettingSection()
                  : null,
              // Settings are kept per Quark and account, so there is
              // nothing to show signed out (#4162).
              phoneBackup:
                  PhoneBackupController.instance.isSupported &&
                      hasHost &&
                      settings.sessionToken != null
                  ? const PhoneBackupSection()
                  : null,
              refreshIntervalSeconds: settings.refreshIntervalSeconds,
              onRefreshIntervalChanged: _setRefreshInterval,
              demoMode: _demoMode,
              onDemoModeChanged: _setDemoMode,
              onHostsChanged: _load,
              onImportCloud: hasHost && settings.sessionToken != null
                  ? () => context.push(AppRoutes.cloudImport)
                  : null,
              onOpenStorage: hasHost
                  ? () => context.go(AppRoutes.adminTab(AdminTab.storage))
                  : null,
              onOpenGoogleDriveImport: hasHost && settings.sessionToken != null
                  ? () => context.push(AppRoutes.googleDriveImport)
                  : null,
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
                      ],
                    )
                  : null,
            ),
          ),
          QuarkTab(
            label: 'Account',
            child: ValueListenableBuilder<bool>(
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
                    avatarVersion: AppSettings.instance.avatarUpdatedAt.value,
                    isBusy: _avatarBusy,
                    error: _avatarError,
                    onPick: _pickAvatar,
                    onRemove: _removeAvatar,
                  ),
                ),
                landingApp: hasHost && settings.sessionToken != null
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
                              AppSettings.instance.effectiveApps,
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
                pinnedApps: hasHost && settings.sessionToken != null
                    ? ListenableBuilder(
                        listenable: Listenable.merge([
                          AppSettings.instance.apps,
                          AppSettings.instance.landingApp,
                          AppSettings.instance.pinnedApps,
                        ]),
                        builder: (context, _) {
                          final available = GrantableApp.fromIds(
                            AppSettings.instance.effectiveApps,
                          );
                          final landingId =
                              AppSettings.instance.landingApp.value;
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
                onOpenAccountAndData: () =>
                    context.push(AppRoutes.accountAndData),
                onOpenUsers: () =>
                    context.go(AppRoutes.adminTab(AdminTab.people)),
              ),
            ),
          ),
          QuarkTab(
            label: 'About',
            child: SettingsAboutTab(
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
          ),
        ],
      ),
    );
  }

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

  /// Shows the new-recovery-phrase dialog (#3183): the password, then the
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
    AppSettings.instance.isAdmin.removeListener(_onAdminChanged);
    _themeColors.removeListener(_onAdminChanged);
    _totpController.dispose();
    super.dispose();
  }
}
