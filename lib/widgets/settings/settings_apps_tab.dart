import 'package:material_ui/material_ui.dart';
import 'package:quark/models/calendar_view.dart';
import 'package:quark/models/photo_download_format.dart';
import 'package:quark/widgets/settings/calendar_view_setting.dart';
import 'package:quark/widgets/settings/photo_download_format_setting.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Apps and notifications section of Settings (#5170): per-app defaults
/// split out from the old General tab — notifications (#2493, #3717), Calendar
/// defaults (#2521, #4838, #4845, #4850, #4852), Photos defaults (#3497,
/// #3557, #4172, #4181, #4188, #4496), Music defaults (#4765, #4766) and the
/// household's online lyrics switch, and
/// cloud import / storage shortcuts (#904, #3985).
class SettingsAppsTab extends StatelessWidget {
  /// Creates the Apps and notifications section.
  const SettingsAppsTab({
    this.phoneAlertsPermission,
    this.notifications,
    this.defaultCalendarView,
    this.onDefaultCalendarViewChanged,
    this.newEventReminders,
    this.morningSummary,
    this.calendarColor,
    this.calendarAlerts,
    this.calendarHolidays,
    this.chatNickname,
    this.chatAlerts,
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
    this.vaultAutofill,
    this.onImportCloud,
    this.onOpenStorage,
    this.onOpenGoogleDriveImport,
    this.header,
    super.key,
  });

  /// Shared OS notification permission status banner on mobile; null hides it.
  final Widget? phoneAlertsPermission;

  /// Notification switches and quiet hours; null hides the section.
  final Widget? notifications;

  /// The view Calendar opens on, or null for the screen's own choice.
  final CalendarView? defaultCalendarView;

  /// Called with the view the user picked for Calendar to open on. Null hides
  /// the control.
  final ValueChanged<CalendarView?>? onDefaultCalendarViewChanged;

  /// Default reminder for newly created calendar events (#4850).
  final Widget? newEventReminders;

  /// Daily morning summary settings on phones (#4852).
  final Widget? morningSummary;

  /// Account's calendar color (#4838).
  final Widget? calendarColor;

  /// On-device calendar alerts switch (#4845).
  final Widget? calendarAlerts;

  /// Household public holidays picker and personal show/hide toggle (#4887).
  final Widget? calendarHolidays;

  /// The nickname the account goes by in chat (#5386).
  final Widget? chatNickname;

  /// On-device chat alerts settings (#2427).
  final Widget? chatAlerts;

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

  /// Password autofill service control on Android (#3600).
  final Widget? vaultAutofill;

  /// Opens the guided cloud provider import wizard (#904).
  final VoidCallback? onImportCloud;

  /// Opens Settings' Storage section.
  final VoidCallback? onOpenStorage;

  /// Opens the Google Drive library import screen (#3985).
  final VoidCallback? onOpenGoogleDriveImport;

  /// Shown above the section's content and scrolled with it, such as the
  /// page's disconnected banner; null shows nothing.
  final Widget? header;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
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
      if (onOpenStorage != null)
        SettingsRow(
          key: const ValueKey('settings_open_storage'),
          leading: const Icon(QuarkIcons.storage),
          title: const Text('Storage devices'),
          subtitle: const Text('View, mount and rename drives'),
          chevron: true,
          onTap: onOpenStorage,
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

    final sections = <Widget>[
      ?header,
      ?phoneAlertsPermission,
      ?notifications,
      if (onDefaultCalendarViewChanged != null)
        CalendarViewSetting(
          value: defaultCalendarView,
          onChanged: onDefaultCalendarViewChanged,
        ),
      ?newEventReminders,
      ?morningSummary,
      ?calendarColor,
      ?calendarAlerts,
      ?calendarHolidays,
      ?chatNickname,
      ?chatAlerts,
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
      ?musicLeveling,
      ?musicEqualizer,
      ?lyricsLookup,
      ?vaultAutofill,
      if (importRows.isNotEmpty)
        QuarkSection(
          title: 'Import and storage',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (index, row) in importRows.indexed) ...[
                if (index > 0) const Divider(height: 1),
                row,
              ],
            ],
          ),
        ),
    ];

    return ListView(
      padding: EdgeInsets.all(tokens.spacingMd),
      children: [
        for (final (index, section) in sections.indexed) ...[
          if (index > 0) sectionGap,
          section,
        ],
      ],
    );
  }
}
