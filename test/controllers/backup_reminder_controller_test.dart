import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/backup_reminder_controller.dart';
import 'package:quark/controllers/calendar_alerts_controller.dart';
import 'package:quark/controllers/chat_reminders_controller.dart';
import 'package:quark/controllers/local_alerts_permission_controller.dart';
import 'package:quark/controllers/morning_summary_controller.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/services/local_alerts.dart';

/// The phone's own reminder that a week went by without a backup (#5572).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late DateTime now;
  late _Phone phone;
  late _Backup backup;
  late LocalAlertsPermissionController permission;
  late bool allowed;
  late bool enabled;

  setUp(() {
    now = DateTime(2026, 12, 2, 9);
    phone = _Phone();
    backup = _Backup()..catchUpFrom = DateTime(2026, 12, 2, 3, 15);
    allowed = true;
    enabled = true;
    permission = LocalAlertsPermissionController(
      isSupported: () => true,
      areAllowed: () async => allowed,
      askPermission: () async => allowed = true,
      loadAsked: () async => false,
      saveAsked: () async {},
    );
    addTearDown(permission.dispose);
  });

  BackupReminderController build({bool supported = true}) {
    final controller = BackupReminderController(
      backup: backup,
      isLoaded: () => backup.isLoaded,
      catchUpFrom: () => backup.catchUpFrom,
      wifiOnly: () => backup.wifiOnly,
      isSupported: () => supported,
      permission: permission,
      scheduleAlert: phone.schedule,
      cancelAlert: phone.cancel,
      loadEnabled: () async => enabled,
      saveEnabled: (value) async => enabled = value,
      clock: () => now,
    );
    addTearDown(controller.dispose);
    return controller;
  }

  Future<BackupReminderController> started() async {
    final controller = build();
    await controller.start();
    return controller;
  }

  List<DateTime> times() => [for (final a in phone.waiting) a.at];

  test('schedules one a week ahead of time, in the daytime', () async {
    await started();

    expect(times(), [
      DateTime(2026, 12, 9, 10),
      DateTime(2026, 12, 16, 10),
      DateTime(2026, 12, 23, 10),
      DateTime(2026, 12, 30, 10),
    ]);
    final first = phone.waiting.first;
    expect(first.title, "Your photos haven't backed up in 7 days");
    expect(first.body, 'Open Quark on Wi-Fi to catch up.');
    expect(first.link, 'quark://app/photos/phone-backup');
    expect(first.channel, LocalAlertChannel.phoneBackup);
    expect(phone.waiting[1].title, "Your photos haven't backed up in 14 days");
  });

  test('never comes before 7 full days are up', () async {
    backup.catchUpFrom = DateTime(2026, 12, 1, 18);
    await started();

    expect(times().first, DateTime(2026, 12, 9, 10));
  });

  test('leaves Wi-Fi out when backup may use mobile data', () async {
    backup.wifiOnly = false;
    await started();

    expect(phone.waiting.first.body, 'Open Quark to catch up.');
  });

  test('a finished run moves every reminder', () async {
    final controller = await started();

    now = DateTime(2026, 12, 5, 12);
    backup.change(() => backup.catchUpFrom = DateTime(2026, 12, 5, 9));
    await controller.sync();

    expect(times().first, DateTime(2026, 12, 12, 10));
    expect(phone.waiting, hasLength(BackupReminderController.weeks));
  });

  test('a run that changes nothing schedules nothing again', () async {
    final controller = await started();
    final scheduled = phone.scheduled;

    backup.change(() {});
    await controller.sync();

    expect(phone.scheduled, scheduled);
  });

  test('already overdue, the next one waits for the next week', () async {
    now = DateTime(2026, 12, 10, 8);
    await started();

    expect(times().first, DateTime(2026, 12, 16, 10));
    expect(
      phone.waiting.first.title,
      "Your photos haven't backed up in 14 days",
    );
  });

  test('turning backup off or signing out cancels them', () async {
    final controller = await started();
    expect(phone.waiting, isNotEmpty);

    backup.change(() => backup.catchUpFrom = null);
    await controller.sync();

    expect(phone.waiting, isEmpty);
  });

  test('cancels what an earlier launch left once signed out', () async {
    await started();
    backup.catchUpFrom = null;
    await started();

    expect(phone.waiting, isEmpty);
  });

  test('leaves them alone until the backup state is read', () async {
    await started();
    backup
      ..isLoaded = false
      ..catchUpFrom = null;
    final relaunched = await started();
    expect(phone.waiting, hasLength(BackupReminderController.weeks));

    backup.change(() => backup.isLoaded = true);
    await relaunched.sync();
    expect(phone.waiting, isEmpty);
  });

  test('follows the shared notification permission', () async {
    allowed = false;
    final controller = await started();
    expect(phone.waiting, isEmpty);

    allowed = true;
    await permission.refresh();
    await controller.sync();
    expect(phone.waiting, hasLength(BackupReminderController.weeks));

    allowed = false;
    await permission.refresh();
    await controller.sync();
    expect(phone.waiting, isEmpty);
  });

  test('the switch cancels them, and asks permission when turned on', () async {
    final controller = await started();

    await controller.setEnabled(false);
    expect(enabled, isFalse);
    expect(controller.enabled, isFalse);
    expect(phone.waiting, isEmpty);

    allowed = false;
    await permission.refresh();
    await controller.setEnabled(true);
    expect(enabled, isTrue);
    expect(permission.isAllowed, isTrue);
    expect(phone.waiting, hasLength(BackupReminderController.weeks));
  });

  test('a background wake syncs without start', () async {
    await build().sync();

    expect(phone.waiting, hasLength(BackupReminderController.weeks));
  });

  test('a failed schedule is tried again', () async {
    phone.failing = true;
    final controller = await started();
    expect(phone.waiting, isEmpty);

    phone.failing = false;
    await controller.sync();
    expect(phone.waiting, hasLength(BackupReminderController.weeks));
  });

  test('does nothing off iOS and Android', () async {
    final controller = build(supported: false);
    await controller.start();
    await controller.sync();

    expect(phone.scheduled, 0);
    expect(phone.canceled, 0);
  });

  test('ids stay clear of every other alert and fit in 32 bits', () {
    expect(
      BackupReminderController.idBase,
      greaterThanOrEqualTo(
        ChatRemindersController.alertIdBase +
            ChatRemindersController.alertIdSpan,
      ),
    );
    expect(
      BackupReminderController.idBase + BackupReminderController.weeks,
      lessThan(1 << 31),
    );
  });

  test('every waiting alert fits in the 64 iOS keeps', () {
    expect(
      CalendarAlertsController.maxAlerts +
          MorningSummaryController.days +
          BackupReminderController.weeks,
      lessThanOrEqualTo(64),
    );
  });

  test('counts from the same moment as the in-app warning', () {
    final finished = DateTime(2026, 12, 1);
    final turnedOn = DateTime(2026, 12, 3);
    const off = PhoneBackupSettings();
    final on = PhoneBackupSettings(enabled: true, enabledAt: turnedOn);

    expect(off.catchUpFrom(finished), isNull);
    expect(on.catchUpFrom(finished), turnedOn);
    expect(on.catchUpFrom(null), turnedOn);
    expect(on.catchUpFrom(DateTime(2026, 12, 4)), DateTime(2026, 12, 4));
    expect(const PhoneBackupSettings(enabled: true).catchUpFrom(null), isNull);
  });
}

/// The phone's waiting alerts, by id as the phone keeps them.
class _Phone {
  final Map<int, LocalAlert> _alerts = {};
  int scheduled = 0;
  int canceled = 0;
  bool failing = false;

  List<LocalAlert> get waiting =>
      _alerts.values.toList()..sort((a, b) => a.at.compareTo(b.at));

  Future<void> schedule(LocalAlert alert) async {
    if (failing) throw StateError('no alarms');
    scheduled++;
    _alerts[alert.id] = alert;
  }

  Future<void> cancel(int id) async {
    canceled++;
    _alerts.remove(id);
  }
}

/// What the reminder reads of phone backup.
class _Backup extends ChangeNotifier {
  bool isLoaded = true;
  bool wifiOnly = true;
  DateTime? catchUpFrom;

  void change(VoidCallback update) {
    update();
    notifyListeners();
  }
}
