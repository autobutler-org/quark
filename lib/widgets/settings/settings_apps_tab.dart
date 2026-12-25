import 'package:material_ui/material_ui.dart';
import 'package:quark/models/calendar_view.dart';
import 'package:quark/models/photo_download_format.dart';
import 'package:quark/widgets/settings/calendar_view_setting.dart';
import 'package:quark/widgets/settings/photo_download_format_setting.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Apps section of Settings (#5170, #5470): app navigation (opening app
/// and pinned apps), per-app settings grouped cleanly by app (Calendar, Chat,
/// Photos, Music, Books, Vault), and data import shortcuts.
class SettingsAppsTab extends StatelessWidget {
  /// Creates the Apps section.
  const SettingsAppsTab({
    this.landingApp,
    this.pinnedApps,
    this.defaultCalendarView,
    this.onDefaultCalendarViewChanged,
    this.newEventReminders,
    this.calendarColor,
    this.calendarHolidays,
    this.chatNickname,
    this.photoDownloadFormat = PhotoDownloadFormat.original,
    this.onPhotoDownloadFormatChanged,
    this.downloadPrivacy,
    this.photoFolders,
    this.lookBack,
    this.sharedLibrary,
    this.photoMap,
    this.musicLeveling,
    this.musicEqualizer,
    this.lyricsLookup,
    this.musicApps,
    this.readingApps,
    this.vaultAutofill,
    this.onImportCloud,
    this.onOpenGoogleDriveImport,
    this.header,
    super.key,
  });

  /// Opening-app preference ("Quark opens on", #4120).
  final Widget? landingApp;

  /// Drawer pinned-apps preference (#4662).
  final Widget? pinnedApps;

  /// The view Calendar opens on, or null for the screen's own choice.
  final CalendarView? defaultCalendarView;

  /// Called with the view the user picked for Calendar to open on. Null hides
  /// the control.
  final ValueChanged<CalendarView?>? onDefaultCalendarViewChanged;

  /// Default reminder for newly created calendar events (#4850).
  final Widget? newEventReminders;

  /// Account's calendar color (#4838).
  final Widget? calendarColor;

  /// Household public holidays picker and personal show/hide toggle (#4887).
  final Widget? calendarHolidays;

  /// The nickname the account goes by in chat (#5386).
  final Widget? chatNickname;

  /// What downloading a HEIC photo saves (#4188).
  final PhotoDownloadFormat photoDownloadFormat;

  /// Called with the format the user picked for HEIC downloads. Null hides the
  /// section, as on a device that cannot convert HEIC.
  final ValueChanged<PhotoDownloadFormat>? onPhotoDownloadFormatChanged;

  /// What metadata a downloaded photo strips (#4496).
  final Widget? downloadPrivacy;

  /// Folders that feed Photos (#4172).
  final Widget? photoFolders;

  /// Look-back memories switch in Photos (#3497).
  final Widget? lookBack;

  /// Household shared library switch for admins (#4181).
  final Widget? sharedLibrary;

  /// Photo map settings (#3557, #4277).
  final Widget? photoMap;

  /// Music volume leveling control (#4765).
  final Widget? musicLeveling;

  /// Music equalizer control (#4766).
  final Widget? musicEqualizer;

  /// Household switch for looking up lyrics online, for admins.
  final Widget? lyricsLookup;

  /// Connected music player apps (OpenSubsonic, #5424).
  final Widget? musicApps;

  /// Connected reading apps & e-readers (OPDS, #4921).
  final Widget? readingApps;

  /// Password autofill service control on Android (#3600) or QuickType on iOS.
  final Widget? vaultAutofill;

  /// Opens the guided cloud provider import wizard (#904).
  final VoidCallback? onImportCloud;

  /// Opens the Google Drive library import screen (#3985).
  final VoidCallback? onOpenGoogleDriveImport;

  /// Shown above the section's content and scrolled with it, such as the
  /// page's disconnected banner; null shows nothing.
  final Widget? header;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final onDefaultCalendarViewChanged = this.onDefaultCalendarViewChanged;
    final onPhotoDownloadFormatChanged = this.onPhotoDownloadFormatChanged;
    final sectionGap = SizedBox(height: tokens.spacingMd);

    final importRows = <Widget>[
      if (onImportCloud != null)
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
      if (onOpenGoogleDriveImport != null)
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
    ];

    final groups = <({String title, IconData icon, List<Widget> items})>[
      (
        title: 'Navigation',
        icon: QuarkIcons.apps,
        items: <Widget>[?landingApp, ?pinnedApps],
      ),
      (
        title: 'Calendar',
        icon: QuarkIcons.calendar_today_outlined,
        items: <Widget>[
          if (onDefaultCalendarViewChanged != null)
            CalendarViewSetting(
              value: defaultCalendarView,
              onChanged: onDefaultCalendarViewChanged,
            ),
          ?newEventReminders,
          ?calendarColor,
          ?calendarHolidays,
        ],
      ),
      (
        title: 'Chat',
        icon: QuarkIcons.forum_outlined,
        items: <Widget>[?chatNickname],
      ),
      (
        title: 'Photos',
        icon: QuarkIcons.photo_library,
        items: <Widget>[
          if (onPhotoDownloadFormatChanged != null)
            PhotoDownloadFormatSetting(
              value: photoDownloadFormat,
              onChanged: onPhotoDownloadFormatChanged,
            ),
          ?downloadPrivacy,
          ?photoFolders,
          ?lookBack,
          ?sharedLibrary,
          ?photoMap,
        ],
      ),
      (
        title: 'Music',
        icon: QuarkIcons.music_note,
        items: <Widget>[
          ?musicLeveling,
          ?musicEqualizer,
          ?lyricsLookup,
          ?musicApps,
        ],
      ),
      (
        title: 'Books',
        icon: QuarkIcons.menu_book_outlined,
        items: <Widget>[?readingApps],
      ),
      (
        title: 'Vault',
        icon: QuarkIcons.lock_outline,
        items: <Widget>[?vaultAutofill],
      ),
      (
        title: 'Import',
        icon: QuarkIcons.cloud_sync_outlined,
        items: <Widget>[
          if (importRows.isNotEmpty)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (index, row) in importRows.indexed) ...[
                  if (index > 0) const Divider(height: 1),
                  row,
                ],
              ],
            ),
        ],
      ),
    ];

    final visibleGroups = [
      for (final group in groups)
        if (group.items.isNotEmpty) group,
    ];

    return ListView(
      padding: EdgeInsets.all(tokens.spacingMd),
      children: [
        if (header != null) ...[header!, sectionGap],
        for (final (groupIndex, group) in visibleGroups.indexed) ...[
          if (groupIndex > 0) ...[
            SizedBox(height: tokens.spacingLg),
            Divider(height: 1, color: tokens.border),
            SizedBox(height: tokens.spacingMd),
          ],
          Row(
            key: ValueKey('settings_apps_group_${group.title.toLowerCase()}'),
            children: [
              Icon(group.icon, size: 18, color: tokens.mutedForeground),
              SizedBox(width: tokens.spacingSm),
              Expanded(
                child: Text(
                  group.title,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: tokens.spacingSm),
          for (final (index, item) in group.items.indexed) ...[
            if (index > 0) sectionGap,
            item,
          ],
        ],
      ],
    );
  }
}
