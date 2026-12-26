import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/local_alerts_permission_controller.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/router.dart' show AppRoutes;
import 'package:quark/services/backup_reminder_prefs.dart';
import 'package:quark/services/local_alerts.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// The phone's own reminder that its photos have not backed up in 7 days
/// (#5572).
///
/// It is a [LocalAlert] scheduled ahead of time, so the phone shows it even
/// when nothing has woken Quark since. A finished run moves it: the first
/// one comes [PhoneBackupConfig.catchUpAfter] after
/// [PhoneBackupController.catchUpFrom], the moment the Phone backup screen's
/// warning counts from, and then one a week, [weeks] of them in all. Each
/// waits for [hour] o'clock, since a backup often finishes at night. A tap
/// opens the Phone backup screen, and opening Quark starts a backup.
///
/// Nothing is scheduled with backup off, signed out, with the switch in
/// Settings > Notifications off, or while the phone does not allow Quark's
/// notifications ([LocalAlertsPermissionController]).
///
/// [start] keeps it in step while the app runs. A background wake has no
/// [start]: it calls [sync] once its run is over.
class BackupReminderController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller. The defaults are the app's own backup and the
  /// real phone.
  BackupReminderController({
    Listenable? backup,
    bool Function()? isLoaded,
    DateTime? Function()? catchUpFrom,
    bool Function()? wifiOnly,
    bool Function()? isSupported,
    LocalAlertsPermissionController? permission,
    Future<void> Function(LocalAlert alert) scheduleAlert =
        LocalAlerts.schedule,
    Future<void> Function(int id) cancelAlert = LocalAlerts.cancel,
    Future<bool> Function() loadEnabled = BackupReminderPrefs.load,
    Future<void> Function(bool enabled) saveEnabled = BackupReminderPrefs.save,
    DateTime Function() clock = DateTime.now,
  }) : _backup = backup ?? PhoneBackupController.instance,
       _isLoaded = isLoaded ?? (() => PhoneBackupController.instance.isLoaded),
       _catchUpFrom =
           catchUpFrom ?? (() => PhoneBackupController.instance.catchUpFrom),
       _wifiOnly =
           wifiOnly ?? (() => PhoneBackupController.instance.settings.wifiOnly),
       _isSupported =
           isSupported ?? (() => PhoneBackupController.instance.isSupported),
       _permission = permission ?? LocalAlertsPermissionController.instance,
       _scheduleAlert = scheduleAlert,
       _cancelAlert = cancelAlert,
       _loadEnabled = loadEnabled,
       _saveEnabled = saveEnabled,
       _clock = clock;

  /// The app's one reminder, which Settings shows and `main` starts.
  static final BackupReminderController instance = BackupReminderController();

  /// How many weekly reminders wait at once. iOS keeps 64 waiting alerts per
  /// app, which `CalendarAlertsController.maxAlerts` leaves room for.
  static const int weeks = 4;

  /// The hour of the day a reminder comes.
  static const int hour = 10;

  /// The first alert id the reminder uses, above the chat reminders' ids.
  static const int idBase = 2140000000;

  final Listenable _backup;
  final bool Function() _isLoaded;
  final DateTime? Function() _catchUpFrom;
  final bool Function() _wifiOnly;
  final bool Function() _isSupported;
  final LocalAlertsPermissionController _permission;
  final Future<void> Function(LocalAlert alert) _scheduleAlert;
  final Future<void> Function(int id) _cancelAlert;
  final Future<bool> Function() _loadEnabled;
  final Future<void> Function(bool enabled) _saveEnabled;
  final DateTime Function() _clock;

  bool _enabled = true;
  bool _started = false;
  Future<void>? _loading;

  /// What the phone was last given, so a backup's progress does not schedule
  /// the same alerts over and over.
  String? _scheduled;

  Future<void>? _syncing;
  bool _syncAgain = false;

  /// Whether this device backs up a phone library at all: iOS and Android.
  bool get isSupported => _isSupported();

  /// Whether the reminder is on for this phone. On until turned off.
  bool get enabled => _enabled;

  /// Schedules the reminder and keeps it in step with the backup and the
  /// phone's permission. Does nothing off iOS and Android. Safe to call more
  /// than once.
  Future<void> start() async {
    if (_started || !isSupported) return;
    _started = true;
    _backup.addListener(_onChanged);
    _permission.addListener(_onChanged);
    await sync();
  }

  void _onChanged() => unawaited(sync());

  /// Reads the stored switch and the phone's permission, once.
  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      _enabled = await _loadEnabled();
    } catch (e) {
      debugPrint('[backup_reminder_controller.dart] Failed to load: $e');
    }
    await _permission.start();
    notifyListeners();
  }

  /// Turns the reminder on or off for this phone. Turning it on asks the
  /// phone to allow notifications when it does not yet; turning it off
  /// cancels every one waiting.
  Future<void> setEnabled(bool enabled) async {
    await load();
    _enabled = enabled;
    notifyListeners();
    try {
      await _saveEnabled(enabled);
    } catch (e) {
      debugPrint('[backup_reminder_controller.dart] Failed to save: $e');
    }
    if (enabled && !_permission.isAllowed) {
      await _permission.requestPermission();
    }
    await sync();
  }

  /// Schedules the coming reminders, or cancels them when there should be
  /// none. Leaves them alone until the backup's own state has been read.
  /// Never throws. One sync runs at a time; a call during one runs again
  /// after it.
  Future<void> sync() {
    if (!isSupported) return Future<void>.value();
    final running = _syncing;
    if (running != null) {
      _syncAgain = true;
      return running;
    }
    return _syncing = _syncLoop().whenComplete(() => _syncing = null);
  }

  Future<void> _syncLoop() async {
    await load();
    do {
      _syncAgain = false;
      try {
        await _syncOnce();
      } catch (e) {
        debugPrint('[backup_reminder_controller.dart] Failed to sync: $e');
      }
    } while (_syncAgain);
  }

  Future<void> _syncOnce() async {
    if (!_isLoaded() || !_permission.hasLoaded) return;
    final from = _enabled && _permission.isAllowed ? _catchUpFrom() : null;
    final alerts = from == null
        ? const <LocalAlert>[]
        : alertsFor(from, _clock(), wifiOnly: _wifiOnly());
    final signature = [for (final a in alerts) '${a.at}|${a.body}'].join('\n');
    if (signature == _scheduled) return;
    _scheduled = null;
    for (var i = 0; i < weeks; i++) {
      await (i < alerts.length
          ? _scheduleAlert(alerts[i])
          : _cancelAlert(idBase + i));
    }
    _scheduled = signature;
  }

  /// The next [weeks] reminders after [now] for a phone whose last backup
  /// counts [from]: one for each full [PhoneBackupConfig.catchUpAfter] gone
  /// by, at [hour] o'clock or the next day's.
  static List<LocalAlert> alertsFor(
    DateTime from,
    DateTime now, {
    required bool wifiOnly,
  }) {
    final period = PhoneBackupConfig.catchUpAfter.inDays;
    final start = from.toLocal();
    final sameDay = !DateTime(
      start.year,
      start.month,
      start.day,
      hour,
    ).isBefore(start);
    DateTime at(int week) => DateTime(
      start.year,
      start.month,
      start.day + week * period + (sameDay ? 0 : 1),
      hour,
    );
    var first = 1;
    while (!at(first).isAfter(now)) {
      first++;
    }
    return [
      for (var i = 0; i < weeks; i++)
        LocalAlert(
          id: idBase + i,
          at: at(first + i),
          title: PhoneBackupText.reminderTitle((first + i) * period),
          body: PhoneBackupText.reminderBody(wifiOnly: wifiOnly),
          link: 'quark://app${AppRoutes.phoneBackup}',
          channel: LocalAlertChannel.phoneBackup,
        ),
    ];
  }

  @override
  void dispose() {
    if (_started) {
      _backup.removeListener(_onChanged);
      _permission.removeListener(_onChanged);
    }
    super.dispose();
  }
}
