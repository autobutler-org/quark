import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/calendar_view.dart';
import 'package:quark/models/photo_download_format.dart';
import 'package:quark/widgets/host_manager.dart';
import 'package:quark/widgets/layout/remote_access_pause_banner.dart';
import 'package:quark/widgets/settings/calendar_view_setting.dart';
import 'package:quark/widgets/settings/photo_download_format_setting.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:tailnet_flutter/tailnet_flutter.dart';

/// The General tab of Settings (#2350): backend hosts, theme, the high
/// contrast switch (#2601), the left-handed switch (#1812), the theme color (#2740), the view Calendar opens on
/// (#2521) with the [morningSummary] under it (#4852), the [newEventReminders] a new event starts with (#4850), the [calendarColor] (#4838), the [calendarAlerts] switch (#4845), the [chatAlerts] (#2427), the [notifications] switches (#2493), the [photoCache] (#4221), what a HEIC photo downloads as (#4188), [phoneBackup] (#4162), the [photoFolders] (#4172), the [photoMap] (#3557), the [lookBack] switch (#3497), the [sharedLibrary] section (#4181), [musicLeveling] (#4765), the [musicEqualizer] (#4766), the auto-refresh interval and demo mode, plus a link to the
/// drives, and last a **This device** section with [thisPhone], this
/// device's own remote access (#4152). Beta switches live on Settings'
/// Maintenance section (#2542).
///
/// First because it holds the backend hosts, which every "manage hosts" link
/// in the app lands on. The page owns the values; this tab renders them and
/// reports changes.
class SettingsGeneralTab extends StatelessWidget {
  /// Creates the tab.
  const SettingsGeneralTab({
    required this.theme,
    required this.onThemeChanged,
    this.highContrast = false,
    this.onHighContrastChanged,
    this.leftHanded = false,
    this.onLeftHandedChanged,
    required this.themeColor,
    required this.followsQuarkThemeColor,
    required this.quarkThemeColor,
    this.onThemeColorChanged,
    this.onQuarkThemeColorChanged,
    this.defaultCalendarView,
    this.onDefaultCalendarViewChanged,
    this.newEventReminders,
    this.calendarColor,
    this.calendarAlerts,
    this.chatAlerts,
    this.notifications,
    this.photoCache,
    this.photoDownloadFormat = PhotoDownloadFormat.original,
    this.onPhotoDownloadFormatChanged,
    this.downloadPrivacy,
    this.phoneBackup,
    this.morningSummary,
    this.photoFolders,
    this.photoMap,
    this.lookBack,
    this.sharedLibrary,
    this.musicLeveling,
    this.musicEqualizer,
    required this.refreshIntervalSeconds,
    required this.onRefreshIntervalChanged,
    required this.demoMode,
    required this.onDemoModeChanged,
    required this.onHostsChanged,
    this.onImportCloud,
    this.onOpenStorage,
    this.onOpenGoogleDriveImport,
    this.thisPhone,
    this.header,
    @visibleForTesting this.runsOnDeviceNode,
    super.key,
  });

  /// The selected theme.
  final ThemeMode theme;

  /// Called with the theme the user picked.
  final ValueChanged<ThemeMode> onThemeChanged;

  /// Whether the high-contrast themes are switched on.
  final bool highContrast;

  /// Called when the user flips high contrast. Null hides the switch.
  final ValueChanged<bool>? onHighContrastChanged;

  /// Whether the navigation controls are mirrored for the left hand.
  final bool leftHanded;

  /// Called when the user flips left-handed mode. Null hides the switch.
  final ValueChanged<bool>? onLeftHandedChanged;

  /// The theme color the app wears: the user's own, or the Quark's while
  /// [followsQuarkThemeColor].
  final QuarkThemeColor themeColor;

  /// Whether the user follows the Quark's default theme color rather than one of
  /// their own.
  final bool followsQuarkThemeColor;

  /// The Quark's default theme color, which an admin sets.
  final QuarkThemeColor quarkThemeColor;

  /// Called with the storage string of the theme color the user picked for
  /// themselves, empty to follow the Quark's. Null hides the section, as
  /// when nobody is signed in.
  final ValueChanged<String>? onThemeColorChanged;

  /// Called with the storage string of the theme color an admin picked as the
  /// Quark's default. Null hides the section, as it is for a non-admin.
  final ValueChanged<String>? onQuarkThemeColorChanged;

  /// The view Calendar opens on, or null for the screen's own choice.
  final CalendarView? defaultCalendarView;

  /// Called with the view the user picked for Calendar to open on. Null
  /// hides the section.
  final ValueChanged<CalendarView?>? onDefaultCalendarViewChanged;

  /// The choice of the reminder a new calendar event starts with (#4850),
  /// shown under the view Calendar opens on; null shows nothing, as signed
  /// out.
  final Widget? newEventReminders;

  /// The section choosing the account's calendar color (#4838), shown under
  /// the view Calendar opens on; null shows nothing, as signed out.
  final Widget? calendarColor;

  /// The switch for calendar alerts on this phone (#4845), shown under the
  /// calendar's view; null shows nothing, as on the web.
  final Widget? calendarAlerts;

  /// The section for chat alerts on phones (#2427), shown under
  /// [calendarAlerts]; null shows nothing, as on the web or without Chat.
  final Widget? chatAlerts;

  /// The control for which notifications the account receives, shown under
  /// the calendar setting; null shows nothing.
  final Widget? notifications;

  /// The section sizing and clearing the photos kept on this device
  /// (#4221), and the albums kept on it for offline viewing (#4222), shown
  /// under [notifications]; null shows nothing, as on the web.
  final Widget? photoCache;

  /// What downloading a HEIC photo saves (#4188).
  final PhotoDownloadFormat photoDownloadFormat;

  /// Called with the format the user picked for HEIC downloads. Null hides
  /// the section, as on a device that cannot convert HEIC.
  final ValueChanged<PhotoDownloadFormat>? onPhotoDownloadFormatChanged;

  /// The section choosing what a downloaded photo loses (#4496), shown under
  /// the download format; null shows nothing.
  final Widget? downloadPrivacy;

  /// The Phone backup section (#4162), shown under [photoCache]; null shows
  /// nothing, as everywhere but iOS and Android.
  final Widget? phoneBackup;

  /// The morning summary's section (#4852), shown under the view Calendar
  /// opens on; null shows nothing, as signed out and off iOS and Android.
  final Widget? morningSummary;

  /// The section choosing which folders feed Photos (#4172), shown under
  /// [photoCache]; null shows nothing, as signed out.
  final Widget? photoFolders;

  /// The photo map's section (#3557, #4277), under demo mode; null shows
  /// nothing, as signed out.
  final Widget? photoMap;

  /// The switch for the look-back in Photos (#3497), shown under
  /// [photoFolders]; null shows nothing, as signed out.
  final Widget? lookBack;

  /// The section turning on the household's shared library (#4181), shown
  /// under [lookBack]; null shows nothing, as for anyone but an admin.
  final Widget? sharedLibrary;

  /// The section choosing music volume leveling (#4765), shown under
  /// [phoneBackup]; null shows nothing.
  final Widget? musicLeveling;

  /// The music equalizer (#4766), shown under [musicLeveling]; null shows
  /// nothing, as signed out.
  final Widget? musicEqualizer;

  /// How often pages refresh themselves, in seconds; 0 is off.
  final int refreshIntervalSeconds;

  /// Called with the interval the user picked, in seconds.
  final ValueChanged<int> onRefreshIntervalChanged;

  /// Whether demo mode is on.
  final bool demoMode;

  /// Called when the user flips demo mode.
  final ValueChanged<bool> onDemoModeChanged;

  /// Called after a host is added, removed or switched.
  final VoidCallback onHostsChanged;

  /// Opens the guided cloud provider import wizard (#904). Null hides the row,
  /// as when signed out or no Quark is configured.
  final VoidCallback? onImportCloud;

  /// Opens the drives page. Null hides the link, as when no Quark is set.
  final VoidCallback? onOpenStorage;

  /// Opens the Google Drive library import screen (#3985). Null hides the row,
  /// as when signed out or no Quark is configured.
  final VoidCallback? onOpenGoogleDriveImport;

  /// This device's own remote access switch, under **This device** at the
  /// bottom (#4152). Null leaves the section out, as when no Quark is set.
  /// Where [EmbeddedTunnel.runsOnDeviceNode] is false (macOS, Windows, and
  /// web) the switch is left out: macOS and Windows say
  /// [desktopRemoteAccessUnavailable] once instead, and web says nothing
  /// (#3779, #4097).
  final Widget? thisPhone;

  /// Shown above the tab's content and scrolled with it, such as the
  /// page's disconnected banner; null shows nothing.
  final Widget? header;

  /// Overrides [EmbeddedTunnel.runsOnDeviceNode] in widget tests so tests can
  /// cover both an on-device node and a stubbed desktop host regardless of the
  /// host OS running the test suite.
  final bool? runsOnDeviceNode;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final tokens = QuarkTokens.of(context);
    final onThemeColorChanged = this.onThemeColorChanged;
    final onQuarkThemeColorChanged = this.onQuarkThemeColorChanged;
    final onDefaultCalendarViewChanged = this.onDefaultCalendarViewChanged;
    final onPhotoDownloadFormatChanged = this.onPhotoDownloadFormatChanged;
    final onDevice = runsOnDeviceNode ?? EmbeddedTunnel.runsOnDeviceNode;
    final thisPhone = onDevice
        ? this.thisPhone
        : this.thisPhone != null && !kIsWeb
        ? const Text(desktopRemoteAccessUnavailable)
        : null;
    final sectionGap = SizedBox(height: tokens.spacingMd);
    return ListView(
      padding: EdgeInsets.all(tokens.spacingMd),
      children: [
        if (header != null) ...[header!, sectionGap],
        QuarkSection(
          title: 'Backend hosts',
          child: HostManager(onChanged: onHostsChanged),
        ),
        sectionGap,
        QuarkSection(
          title: 'Theme',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              RadioGroup<ThemeMode>(
                groupValue: theme,
                onChanged: (v) {
                  if (v != null) onThemeChanged(v);
                },
                child: Column(
                  children: [
                    for (final (label, value) in const [
                      ('System', ThemeMode.system),
                      ('Light', ThemeMode.light),
                      ('Dark', ThemeMode.dark),
                    ])
                      RadioListTile<ThemeMode>(
                        contentPadding: EdgeInsets.zero,
                        minTileHeight: kMinInteractiveDimension,
                        minVerticalPadding: tokens.spacingSm,
                        horizontalTitleGap: tokens.spacingSm,
                        title: Text(label, style: textTheme.bodyMedium),
                        value: value,
                      ),
                  ],
                ),
              ),
              if (onHighContrastChanged != null) ...[
                const Divider(height: 1),
                SettingsRow.toggle(
                  key: const ValueKey('settings_high_contrast'),
                  title: const Text('High contrast'),
                  subtitle: const Text(
                    'Stronger colors and bolder outlines, so text and '
                    'buttons are easier to see.',
                  ),
                  value: highContrast,
                  onChanged: onHighContrastChanged,
                ),
              ],
              if (onLeftHandedChanged != null) ...[
                const Divider(height: 1),
                SettingsRow.toggle(
                  key: const ValueKey('settings_left_handed'),
                  title: const Text('Left-handed mode'),
                  subtitle: const Text(
                    'Moves the menu button and the menu to the right, and '
                    'floating buttons to the left.',
                  ),
                  value: leftHanded,
                  onChanged: onLeftHandedChanged,
                ),
              ],
            ],
          ),
        ),
        if (onThemeColorChanged != null) ...[
          sectionGap,
          QuarkSection(
            title: 'Theme color',
            child: QuarkThemeColorPicker(
              key: const ValueKey('settings_theme_color'),
              value: themeColor,
              usingDefault: followsQuarkThemeColor,
              onChanged: (picked) => onThemeColorChanged(picked.storageValue),
              onUseDefault: () => onThemeColorChanged(''),
            ),
          ),
        ],
        if (onQuarkThemeColorChanged != null) ...[
          sectionGap,
          QuarkSection(
            title: "This Quark's default",
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'The theme color for everyone who has not picked their own.',
                ),
                SizedBox(height: tokens.spacingSm),
                QuarkThemeColorPicker(
                  key: const ValueKey('settings_quark_theme_color'),
                  value: quarkThemeColor,
                  onChanged: (picked) =>
                      onQuarkThemeColorChanged(picked.storageValue),
                ),
              ],
            ),
          ),
        ],
        if (onDefaultCalendarViewChanged != null) ...[
          sectionGap,
          CalendarViewSetting(
            value: defaultCalendarView,
            onChanged: onDefaultCalendarViewChanged,
          ),
        ],
        if (newEventReminders != null) ...[sectionGap, newEventReminders!],
        if (morningSummary != null) ...[sectionGap, morningSummary!],
        if (calendarColor != null) ...[sectionGap, calendarColor!],
        if (calendarAlerts != null) ...[sectionGap, calendarAlerts!],
        if (chatAlerts != null) ...[sectionGap, chatAlerts!],
        if (notifications != null) ...[sectionGap, notifications!],
        if (photoCache != null) ...[sectionGap, photoCache!],
        if (onPhotoDownloadFormatChanged != null) ...[
          sectionGap,
          PhotoDownloadFormatSetting(
            value: photoDownloadFormat,
            onChanged: onPhotoDownloadFormatChanged,
          ),
        ],
        if (downloadPrivacy != null) ...[sectionGap, downloadPrivacy!],
        if (photoFolders != null) ...[sectionGap, photoFolders!],
        if (lookBack != null) ...[sectionGap, lookBack!],
        if (sharedLibrary != null) ...[sectionGap, sharedLibrary!],
        if (phoneBackup != null) ...[sectionGap, phoneBackup!],
        if (musicLeveling != null) ...[sectionGap, musicLeveling!],
        if (musicEqualizer != null) ...[sectionGap, musicEqualizer!],
        sectionGap,
        QuarkSection(
          title: 'Auto-refresh interval',
          child: QuarkDropdownField<int>(
            initialValue: refreshIntervalSeconds,
            items: const [
              DropdownMenuItem(value: 0, child: Text('Disabled')),
              DropdownMenuItem(value: 10, child: Text('10 seconds')),
              DropdownMenuItem(value: 15, child: Text('15 seconds')),
              DropdownMenuItem(value: 30, child: Text('30 seconds')),
              DropdownMenuItem(value: 60, child: Text('1 minute')),
              DropdownMenuItem(value: 120, child: Text('2 minutes')),
              DropdownMenuItem(value: 300, child: Text('5 minutes')),
            ],
            onChanged: (v) {
              if (v != null) onRefreshIntervalChanged(v);
            },
          ),
        ),
        sectionGap,
        SettingsRow.toggle(
          title: const Text('Demo mode'),
          subtitle: const Text(
            'Shows bundled sample photos and albums instead of your '
            'library. Your real files are not affected.',
          ),
          value: demoMode,
          onChanged: onDemoModeChanged,
        ),
        if (photoMap != null) ...[sectionGap, photoMap!],
        if (onImportCloud != null) ...[
          if (photoMap != null) sectionGap else const Divider(height: 1),
          SettingsRow(
            key: const ValueKey('settings_import_cloud'),
            leading: const Icon(QuarkIcons.cloud_sync_outlined),
            title: const Text('Import from cloud provider'),
            subtitle: const Text(
              'Guided import from Google, iCloud, OneDrive, and more',
            ),
            chevron: true,
            onTap: onImportCloud,
          ),
        ],
        // Drives are viewed, mounted and renamed on their own page; Settings
        // kept a second copy of that list until #2350.
        if (onOpenStorage != null) ...[
          if (onImportCloud != null)
            const Divider(height: 1)
          else if (photoMap != null)
            sectionGap
          else
            const Divider(height: 1),
          SettingsRow(
            key: const ValueKey('settings_open_storage'),
            leading: const Icon(QuarkIcons.storage),
            title: const Text('Storage devices'),
            subtitle: const Text('View, mount and rename drives'),
            chevron: true,
            onTap: onOpenStorage,
          ),
        ],
        if (onOpenGoogleDriveImport != null) ...[
          const Divider(height: 1),
          SettingsRow(
            key: const ValueKey('settings_open_google_drive_import'),
            leading: const Icon(QuarkIcons.cloud_done_outlined),
            title: const Text('Import from Google Drive'),
            subtitle: const Text(
              'Copy My Drive onto this Quark as a one-time snapshot',
            ),
            chevron: true,
            onTap: onOpenGoogleDriveImport,
          ),
        ],
        if (thisPhone != null) ...[
          sectionGap,
          QuarkSection(
            key: const ValueKey('settings_this_device'),
            title: 'This device',
            child: thisPhone,
          ),
        ],
      ],
    );
  }
}
