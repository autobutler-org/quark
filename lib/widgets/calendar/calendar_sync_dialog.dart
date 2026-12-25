import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/calendar_controller.dart';
import 'package:quark/controllers/calendar_link_controller.dart';
import 'package:quark/controllers/followed_calendars_controller.dart';
import 'package:quark/controllers/phone_calendar_sync_controller.dart';
import 'package:quark/models/ical_import_result.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/phone_calendar.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/quark_widget.dart';
import 'package:quark/widgets/calendar/calendar_import_summary.dart';
import 'package:quark/widgets/calendar/phone_calendar_sync_section.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Connects the calendar to other calendar apps (#1151): the calendar link
/// Apple Calendar, Google Calendar or Thunderbird polls, which has a key of
/// its own that outlives sign-out and can be replaced or turned off (#4872),
/// shown through [CalendarLinkPanel]; a one-time download of the calendar as
/// a calendar file for an app that cannot reach the Quark; an import of a
/// calendar file another app exported; and the calendars the household follows
/// from a link (#4885), each shown or hidden for this account, renamed,
/// recolored or no longer followed, with the form that follows one more. A
/// Quark that cannot follow calendars gets neither.
///
/// The copy says "calendar link" and "calendar file" (#5457): never the
/// file's format or extension, and never "subscribe", which reads as
/// something paid. The other apps' own menu names are the one exception,
/// because that is what the person has to find there.
///
/// App-side because it reads [calendar], the clipboard, the file picker and
/// the platform's save dialog. Making a new link and turning it off each ask
/// first. A successful import stays open on a [CalendarImportSummary] of what
/// came in and what was left out, with **Done** (#4880).
///
/// Keys: [PhoneCalendarSyncSection]'s (`phone_calendar_*`,
/// `phone_calendar_cloud_private_confirm`,
/// `phone_calendar_cloud_private_cancel`, `phone_calendar_use_icloud_confirm`,
/// `phone_calendar_use_icloud_cancel`), [CalendarLinkPanel]'s,
/// `calendar_link_new_dialog_confirm`,
/// `calendar_link_turn_off_dialog_confirm`, `calendar_download_ics`,
/// `calendar_import_ics`, `calendar_sync_close`, the `FollowedCalendarList`
/// and `CalendarFollowForm` keys, `stop_following` on the confirmation, and,
/// after an import, `calendar_import_done`.
class CalendarSyncDialog extends StatefulWidget {
  /// Creates the dialog over [calendar] and optional [phoneSync].
  const CalendarSyncDialog({required this.calendar, this.phoneSync, super.key});

  /// Loads the link and imports the file.
  final CalendarController calendar;

  /// Coordinates optional two-way sync with this phone's own Calendar app;
  /// defaults to [PhoneCalendarSyncController.instance].
  final PhoneCalendarSyncController? phoneSync;

  @override
  State<CalendarSyncDialog> createState() => _CalendarSyncDialogState();
}

class _CalendarSyncDialogState extends State<CalendarSyncDialog> {
  late final CalendarLinkController _link = CalendarLinkController.of(
    widget.calendar,
  )..load();
  bool _importing = false;
  ICalImportResult? _imported;
  bool _downloading = false;

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  /// Asks with [title] and [body], then runs [step] and says if it failed.
  Future<void> _confirmThen({
    required String title,
    required String body,
    required String confirmLabel,
    required String keyPrefix,
    required bool destructive,
    required Future<void> Function() step,
    required String action,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => ConfirmDeleteDialog(
        title: title,
        body: body,
        confirmLabel: confirmLabel,
        keyPrefix: keyPrefix,
        destructive: destructive,
        onConfirm: () => Navigator.of(dialogContext).pop(true),
        onCancel: () => Navigator.of(dialogContext).pop(false),
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await step();
    } catch (e) {
      if (mounted) showMessage(context, Errors.message(e, action));
    }
  }

  // Bumped after a follow goes through, so the form starts empty again.
  int _followForm = 0;

  FollowedCalendarsController get _followed => widget.calendar.followed;

  PhoneCalendarSyncController get _phoneSync =>
      widget.phoneSync ?? PhoneCalendarSyncController.instance;

  bool get _showsPhoneSync => widget.phoneSync != null
      ? widget.phoneSync!.isSupported
      : PhoneCalendar.platform.isSupported;

  Future<void> _togglePhoneSync(bool enable) async {
    if (!enable) {
      await _phoneSync.setEnabled(false);
      if (_phoneSync.lastError != null && mounted) {
        showMessage(
          context,
          Errors.message(_phoneSync.lastError, 'turn off phone calendar sync'),
        );
      }
      return;
    }

    final ok = await _phoneSync.setEnabled(true);
    if (!mounted) return;
    if (!ok && _phoneSync.needsCloudConfirmation) {
      final useCloud = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => ConfirmDeleteDialog(
          title: 'Use iCloud calendar?',
          body:
              "This phone's calendar syncs through iCloud, so synced Quark "
              'events will be stored in iCloud too. Your private events stay '
              'in Quark unless you choose to include them.',
          confirmLabel: 'Use iCloud calendar',
          cancelLabel: 'Cancel',
          keyPrefix: 'phone_calendar_use_icloud',
          destructive: false,
          onConfirm: () => Navigator.of(dialogContext).pop(true),
          onCancel: () => Navigator.of(dialogContext).pop(false),
        ),
      );
      if (useCloud == true && mounted) {
        await _phoneSync.setEnabled(true, allowCloud: true);
      }
    }
    if (_phoneSync.lastError != null && mounted) {
      showMessage(
        context,
        Errors.message(_phoneSync.lastError, 'turn on phone calendar sync'),
      );
    }
  }

  Future<void> _syncPhoneNow() async {
    await _phoneSync.syncNow();
    if (_phoneSync.lastError != null &&
        !_phoneSync.isOfflineWaiting &&
        mounted) {
      showMessage(
        context,
        Errors.message(_phoneSync.lastError, "sync with this phone's calendar"),
      );
    }
  }

  Future<void> _toggleIncludeHousehold(bool include) => _run(
    () => _phoneSync.setIncludeHouseholdEvents(include),
    'update synced events',
  );

  Future<void> _toggleIncludePrivate(bool include) async {
    if (include && _phoneSync.isCloudContainer) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => ConfirmDeleteDialog(
          title: 'Include private events in iCloud?',
          body:
              "This phone's calendar syncs through iCloud, so private events "
              'in it will be stored in iCloud too.',
          confirmLabel: 'Include private events',
          cancelLabel: 'Keep off',
          keyPrefix: 'phone_calendar_cloud_private',
          destructive: false,
          onConfirm: () => Navigator.of(dialogContext).pop(true),
          onCancel: () => Navigator.of(dialogContext).pop(false),
        ),
      );
      if (confirmed != true || !mounted) return;
      await _run(
        () => _phoneSync.setIncludePrivateEvents(true, allowCloudOptIn: true),
        'update synced events',
      );
      return;
    }
    await _run(
      () => _phoneSync.setIncludePrivateEvents(include),
      'update synced events',
    );
  }

  Future<void> _restoreBulkToPhone() =>
      _run(_phoneSync.restoreBulkToPhone, 'restore events to this phone');

  Future<void> _confirmBulkDelete() =>
      _run(_phoneSync.confirmBulkDelete, 'delete the removed events');

  Future<void> _setShowHolidays(bool visible) async {
    try {
      await widget.calendar.holidays.setShowHolidays(visible);
    } catch (e) {
      if (mounted) {
        showMessage(
          context,
          Errors.message(e, visible ? 'show holidays' : 'hide holidays'),
        );
      }
    }
  }

  @override
  void initState() {
    super.initState();
    // A refusal from the last time the dialog was open is not news.
    _followed.clearFollowError();
    if (_showsPhoneSync && !_phoneSync.isLoaded) {
      _phoneSync.load();
    }
  }

  Future<void> _follow(String link, String name) async {
    if (await _followed.follow(link, name) && mounted) {
      setState(() => _followForm++);
    }
  }

  Future<void> _setVisible(int id, bool visible) async {
    try {
      await _followed.setVisible(id, visible);
    } catch (e) {
      if (mounted) {
        showMessage(
          context,
          Errors.message(
            e,
            visible ? 'show the calendar' : 'hide the calendar',
          ),
        );
      }
    }
  }

  Future<void> _rename(int id) async {
    final calendar = _followed.byId(id);
    if (calendar == null) return;
    final name = await QuarkWidget.showDialog<String>(
      context,
      builder: (ctx) => QuarkNameDialog(
        title: 'Rename calendar',
        label: 'Name',
        submitLabel: 'Rename',
        initialName: calendar.name,
        maxLength: 200,
        onSubmit: (name) => Navigator.of(ctx).pop(name.trim()),
        onCancel: () => Navigator.of(ctx).pop(),
      ),
    );
    if (name == null || name.isEmpty || name == calendar.name) return;
    await _run(() => _followed.rename(id, name), 'rename the calendar');
  }

  Future<void> _recolor(int id) async {
    final calendar = _followed.byId(id);
    if (calendar == null) return;
    final color = await showDialog<int>(
      context: context,
      builder: (ctx) => CalendarColorDialog(
        name: calendar.name,
        value: calendar.colorIndex,
        onSelected: (index) => Navigator.of(ctx).pop(index),
        onCancel: () => Navigator.of(ctx).pop(),
      ),
    );
    if (color == null || color == calendar.colorIndex) return;
    await _run(() => _followed.recolor(id, color), 'change the color');
  }

  Future<void> _stopFollowing(int id) async {
    final calendar = _followed.byId(id);
    if (calendar == null) return;
    final confirmed = await confirmDestructive(
      context,
      title: 'Stop following ${calendar.name}?',
      body: 'Its events are removed from the calendar for everyone.',
      keyPrefix: 'stop_following',
      confirmLabel: 'Stop following',
    );
    if (!confirmed) return;
    await _run(() => _followed.unfollow(id), 'stop following the calendar');
  }

  /// Runs [change], and says so when the Quark would not make it.
  Future<void> _run(Future<void> Function() change, String action) async {
    try {
      await change();
    } catch (e) {
      if (mounted) showMessage(context, Errors.message(e, action));
    }
  }

  Future<void> _getLink() async {
    try {
      await _link.make();
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'make a calendar link'));
      }
    }
  }

  Future<void> _makeNewLink() => _confirmThen(
    title: 'Make a new link?',
    body:
        'Your current link stops working right away. Afterwards, paste the '
        'new link into every calendar app that used the old one.',
    confirmLabel: 'Make a new link',
    keyPrefix: 'calendar_link_new_dialog',
    destructive: false,
    step: _link.make,
    action: 'make a calendar link',
  );

  Future<void> _turnOff() => _confirmThen(
    title: 'Turn off the link?',
    body:
        'Calendar apps that use it stop getting your events. You can get a '
        'new link at any time.',
    confirmLabel: 'Turn off',
    keyPrefix: 'calendar_link_turn_off_dialog',
    destructive: true,
    step: _link.turnOff,
    action: 'turn off the calendar link',
  );

  Future<void> _download() async {
    setState(() => _downloading = true);
    try {
      final bytes = await widget.calendar.downloadICal();
      final saved = await FilesService.saveBytesToFile(bytes, 'quark.ics');
      if (saved != null && mounted) {
        showMessage(context, 'Saved the calendar file');
      }
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'download the calendar'));
      }
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  Future<void> _import() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['ics'],
    );
    if (file == null || !mounted) return;
    setState(() => _importing = true);
    try {
      final result = await widget.calendar.importICal(await file.readAsBytes());
      if (mounted) setState(() => _imported = result);
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'import the calendar'));
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final heading = Theme.of(context).textTheme.titleSmall;
    final imported = _imported;
    return AlertDialog(
      scrollable: true,
      title: Text(
        imported == null ? 'Sync with other calendar apps' : 'Import finished',
      ),
      content: imported != null
          ? CalendarImportSummary(result: imported)
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Calendar link', style: heading),
                SizedBox(height: tokens.spacingSm),
                const Text(
                  'Paste your calendar link into Apple Calendar (File › New '
                  'Calendar Subscription) or Thunderbird on a device that can reach '
                  'your Quark. Google Calendar (Other calendars › From URL) fetches '
                  'it from Google\'s servers, so it needs remote access turned on. '
                  'Anyone with the link can see your calendar, so share it with no '
                  'one.',
                ),
                SizedBox(height: tokens.spacingSm),
                ListenableBuilder(
                  listenable: _link,
                  builder: (context, _) {
                    final error = _link.error;
                    final link = _link.link;
                    return CalendarLinkPanel(
                      isLoading: _link.isLoading,
                      error: error == null
                          ? null
                          : Errors.message(error, 'load the calendar link'),
                      enabled: link?.enabled ?? false,
                      url: link?.url,
                      lastRead: _link.lastRead,
                      changed: _link.changed,
                      busy: _link.busy,
                      copyUnavailableReason: clipboardUnavailableReason,
                      onGetLink: _getLink,
                      onMakeNewLink: _makeNewLink,
                      onTurnOff: _turnOff,
                      onCopy: (text) => copyToClipboard(context, text),
                    );
                  },
                ),
                if (_showsPhoneSync) ...[
                  SizedBox(height: tokens.spacingLg),
                  ListenableBuilder(
                    listenable: _phoneSync,
                    builder: (context, _) => PhoneCalendarSyncSection(
                      isEnabled: _phoneSync.isEnabled,
                      isSyncing: _phoneSync.isSyncing,
                      statusMessage: _phoneSync.statusMessage,
                      includeHouseholdEvents: _phoneSync.includeHouseholdEvents,
                      includePrivateEvents: _phoneSync.includePrivateEvents,
                      isCloudContainer: _phoneSync.isCloudContainer,
                      hasAttentionState:
                          _phoneSync.isPermissionBlocked ||
                          _phoneSync.hasFatalError,
                      pendingBulkRemovalCount:
                          _phoneSync.pendingBulkRemovalCount,
                      skippedRepeatCount: _phoneSync.skippedNativeEvents.length,
                      conflictCopiesCreated:
                          _phoneSync.lastConflictCopiesCreated,
                      onToggleEnabled: _togglePhoneSync,
                      onSyncNow: _syncPhoneNow,
                      onToggleHouseholdEvents: _toggleIncludeHousehold,
                      onTogglePrivateEvents: _toggleIncludePrivate,
                      onRestoreBulkToPhone: _restoreBulkToPhone,
                      onConfirmBulkDelete: _confirmBulkDelete,
                    ),
                  ),
                ],
                SizedBox(height: tokens.spacingLg),
                Text('Download', style: heading),
                SizedBox(height: tokens.spacingSm),
                const Text(
                  'Or save the calendar once as a calendar file and import it '
                  'anywhere, Google Calendar included. It will not pick up later '
                  'changes.',
                ),
                SizedBox(height: tokens.spacingSm),
                OutlinedButton(
                  key: const ValueKey('calendar_download_ics'),
                  onPressed: _downloading ? null : _download,
                  child: _downloading
                      ? const QuarkLoader(size: 20)
                      : const Text('Download calendar file'),
                ),
                SizedBox(height: tokens.spacingLg),
                Text('Import', style: heading),
                SizedBox(height: tokens.spacingSm),
                const Text(
                  'Add the events from a calendar file exported by another '
                  'calendar app. An event already on the calendar is brought up '
                  'to date, not added twice.',
                ),
                SizedBox(height: tokens.spacingSm),
                FilledButton(
                  key: const ValueKey('calendar_import_ics'),
                  onPressed: _importing ? null : _import,
                  child: _importing
                      ? const QuarkLoader(size: 20)
                      : const Text('Import calendar file'),
                ),
                ListenableBuilder(
                  listenable: widget.calendar.holidays,
                  builder: (context, _) =>
                      !widget.calendar.holidays.isAvailable ||
                          !widget.calendar.holidays.enabled
                      ? const SizedBox.shrink()
                      : Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SizedBox(height: tokens.spacingLg),
                            Text('Public holidays', style: heading),
                            SizedBox(height: tokens.spacingSm),
                            SettingsRow.toggle(
                              key: const ValueKey(
                                'calendar_sync_show_holidays',
                              ),
                              title: const Text('Show holidays'),
                              subtitle: const Text(
                                'Show or hide public holidays on your calendar '
                                'across all your devices.',
                              ),
                              value: widget.calendar.holidays.showHolidays,
                              onChanged: _setShowHolidays,
                            ),
                          ],
                        ),
                ),
                ListenableBuilder(
                  listenable: _followed,
                  builder: (context, _) => !_followed.isAvailable
                      ? const SizedBox.shrink()
                      : Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SizedBox(height: tokens.spacingLg),
                            Text('Calendars you follow', style: heading),
                            SizedBox(height: tokens.spacingSm),
                            FollowedCalendarList(
                              calendars: _followed.items,
                              now: widget.calendar.now,
                              isLoading: _followed.isLoading,
                              error: _followed.error == null
                                  ? null
                                  : Errors.message(
                                      _followed.error,
                                      'load the calendars you follow',
                                    ),
                              onVisibleChanged: _setVisible,
                              onRename: _rename,
                              onChangeColor: _recolor,
                              onStopFollowing: _stopFollowing,
                            ),
                            SizedBox(height: tokens.spacingLg),
                            Text('Follow a calendar', style: heading),
                            SizedBox(height: tokens.spacingSm),
                            CalendarFollowForm(
                              key: ValueKey(
                                'calendar_follow_form_$_followForm',
                              ),
                              isSubmitting: _followed.isFollowing,
                              error: _followed.followError == null
                                  ? null
                                  : Errors.message(
                                      _followed.followError,
                                      'follow the calendar',
                                    ),
                              onSubmit: _follow,
                            ),
                          ],
                        ),
                ),
              ],
            ),
      actions: [
        TextButton(
          key: ValueKey(
            imported == null ? 'calendar_sync_close' : 'calendar_import_done',
          ),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(imported == null ? 'Close' : 'Done'),
        ),
      ],
    );
  }
}
