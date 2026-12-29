import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:quark/controllers/local_alerts_permission_controller.dart';
import 'package:quark/controllers/new_event_reminders_controller.dart';
import 'package:quark/controllers/phone_calendar_sync_controller.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/models/calendar_view.dart';
import 'package:quark/router.dart' show AppRoutes;
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/calendar_alerts_prefs.dart';
import 'package:quark/services/calendar_service.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/local_alerts.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark/utils/calendar_recurrence.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The phone's own alerts for calendar reminders, for the whole app session
/// (#4845).
///
/// It schedules a [LocalAlert] for every reminder due in the next
/// [alertDays] days, and the phone shows each at its time whether or not the
/// app is open and whether or not it can reach the Quark. The reminders are
/// the ones the Calendar page's reminder bar would show this account: those
/// of the events [CalendarEvent.remindsAccount] reminds it of (#4857), the
/// events that are for it, or every event when the account asked in Settings
/// to be reminded of everyone's, and never a followed calendar's. Each sync schedules the whole list and
/// cancels the alerts it scheduled before that are no longer on it, so an
/// event moved, deleted or without its reminder any more loses its alert. It
/// syncs when it starts, when the app comes back to the foreground, when the
/// account changes, when a `calendar_changed` or `resync` event arrives, and
/// when the Calendar page loads or refreshes ([sync]).
///
/// iOS keeps 64 waiting alerts per app, the soonest, and the morning summary
/// (#4852) takes up to 14 of them and the backup reminder (#5572) 4, so it
/// schedules the [maxAlerts] soonest.
/// An event someone adds on another device reaches this phone's alerts only
/// when the app next syncs.
///
/// The app asks the person whether the phone may show alerts when they first
/// save an event with a reminder ([shouldAsk], [requestPermission]), not at
/// sign-in. [setEnabled] turns alerts off for this device, and signing out
/// cancels every one.
///
/// Service calls arrive as function parameters defaulting to the real static
/// methods, so a test passes fakes without a mocking library.
class CalendarAlertsController extends ChangeNotifier {
  /// Creates a controller talking to the real services unless overridden.
  CalendarAlertsController({
    bool Function()? isSupported,
    LocalAlertsPermissionController? permission,
    Future<List<CalendarEvent>> Function(DateTime from, DateTime to)
        listEvents =
        CalendarService.listEvents,
    Future<bool> Function()? areAllowed,
    Future<bool> Function()? askPermission,
    Future<void> Function(LocalAlert alert) scheduleAlert =
        LocalAlerts.schedule,
    Future<void> Function(int id) cancelAlert = LocalAlerts.cancel,
    Future<CalendarAlertsState> Function() loadState = CalendarAlertsPrefs.load,
    Future<void> Function(CalendarAlertsState state) saveState =
        CalendarAlertsPrefs.save,
    Stream<FileEvent> Function() events = _appEvents,
    ValueListenable<String?> Function() session = _appSession,
    ValueListenable<String?> Function() activeHost = _appActiveHost,
    bool Function() use24Hour = _defaultUse24Hour,
    String? Function() username = _appUsername,
    Future<bool> Function() loadRemindEveryone = _appRemindEveryone,
    DateTime Function() clock = DateTime.now,
    bool Function()? isPhoneSyncHealthy,
    Listenable? phoneSyncListenable,
  }) : _permission =
           permission ??
           (areAllowed == null && askPermission == null && isSupported == null
               ? LocalAlertsPermissionController.instance
               : null),
       _isSupported = isSupported ?? (() => LocalAlerts.isSupported),
       _listEvents = listEvents,
       _areAllowed = areAllowed ?? LocalAlerts.areAllowed,
       _askPermission = askPermission ?? LocalAlerts.requestPermission,
       _scheduleAlert = scheduleAlert,
       _cancelAlert = cancelAlert,
       _loadState = loadState,
       _saveState = saveState,
       _events = events,
       _session = session,
       _activeHostSource = activeHost,
       _use24Hour = use24Hour,
       _username = username,
       _loadRemindEveryone = loadRemindEveryone,
       _clock = clock,
       _isPhoneSyncHealthy =
           isPhoneSyncHealthy ??
           (() => PhoneCalendarSyncController.instance.isHealthy),
       _providedPhoneSyncListenable = phoneSyncListenable;

  /// The app's one controller.
  static final CalendarAlertsController instance = CalendarAlertsController();

  /// How many days ahead a reminder gets an alert.
  static const int alertDays = 14;

  /// The most alerts scheduled at once, the soonest first: iOS keeps 64
  /// waiting per app, the morning summary takes up to 14 and the backup
  /// reminder 4.
  static const int maxAlerts = 46;

  /// Alert ids stay under this, the first id the morning summary uses.
  static const int _idLimit = 1000000000;

  /// The longest a reminder comes before its event, in days: a week, the
  /// Quark's limit.
  static const int _longestLeadDays = 7;

  final LocalAlertsPermissionController? _permission;
  final bool Function() _isSupported;
  final Future<List<CalendarEvent>> Function(DateTime from, DateTime to)
  _listEvents;
  final Future<bool> Function() _areAllowed;
  final Future<bool> Function() _askPermission;
  final Future<void> Function(LocalAlert alert) _scheduleAlert;
  final Future<void> Function(int id) _cancelAlert;
  final Future<CalendarAlertsState> Function() _loadState;
  final Future<void> Function(CalendarAlertsState state) _saveState;
  final Stream<FileEvent> Function() _events;
  final ValueListenable<String?> Function() _session;
  final ValueListenable<String?> Function() _activeHostSource;
  final bool Function() _use24Hour;
  final String? Function() _username;
  final Future<bool> Function() _loadRemindEveryone;
  final DateTime Function() _clock;
  final bool Function() _isPhoneSyncHealthy;
  final Listenable? _providedPhoneSyncListenable;
  Listenable? _phoneSyncListenable;

  StreamSubscription<FileEvent>? _subscription;
  ValueListenable<String?>? _sessionToken;
  ValueListenable<String?>? _activeHost;
  AppLifecycleListener? _lifecycle;
  bool _started = false;
  bool _loaded = false;
  bool _allowed = false;
  bool _lastPausedForPhoneSync = false;
  CalendarAlertsState _state = CalendarAlertsPrefs.initial;

  /// What was last scheduled, so the same list is not scheduled twice.
  String? _scheduled;

  Future<void>? _syncing;
  bool _syncAgain = false;

  /// Whether this device alerts at all: iOS, Android and macOS.
  bool get isSupported => _permission?.isSupported ?? _isSupported();

  /// Whether calendar alerts are on for this device. On until turned off.
  bool get enabled => _state.enabled;

  /// Whether the phone does not let the app show alerts, after asking.
  bool get isBlocked =>
      _loaded &&
      !_allowed &&
      (_state.asked || (_permission?.isBlocked ?? false));

  /// What the event form says under its reminder choices.
  CalendarPhoneAlerts get phoneAlerts {
    if (!isSupported) return CalendarPhoneAlerts.elsewhere;
    if (!enabled) return CalendarPhoneAlerts.switchedOff;
    if (isBlocked) return CalendarPhoneAlerts.blocked;
    return CalendarPhoneAlerts.on;
  }

  /// Whether per-event local Quark alerts are paused on this device because
  /// two-way phone calendar sync is active and healthy, letting the phone's
  /// Calendar app deliver event reminders without duplicate buzzing (#5485).
  bool get pausedForPhoneSync => isSupported && _isPhoneSyncHealthy();

  /// Whether saving a reminder should ask the person about alerts: this
  /// phone alerts, they are on, phone calendar sync is not already handling
  /// reminders, the phone does not allow them yet, and the app has not asked.
  bool get shouldAsk =>
      isSupported &&
      _loaded &&
      enabled &&
      !pausedForPhoneSync &&
      !_allowed &&
      !_state.asked &&
      !(_permission?.hasAsked ?? false);

  bool get _signedIn => _sessionToken?.value != null;

  /// Reads what this phone keeps and whether it allows alerts, subscribes to
  /// the events stream, the session and the app's lifecycle, and syncs. Does
  /// nothing off iOS, Android and macOS. Safe to call more than once.
  Future<void> start() async {
    if (_started || !isSupported) return;
    _started = true;
    _subscription = _events().listen(_onEvent);
    _lifecycle = AppLifecycleListener(onResume: _onResume);
    _sessionToken = _session()..addListener(_onSessionChanged);
    _activeHost = _activeHostSource()..addListener(_onSessionChanged);
    _permission?.addListener(_onPermissionChanged);
    _lastPausedForPhoneSync = pausedForPhoneSync;
    _phoneSyncListenable =
        _providedPhoneSyncListenable ?? PhoneCalendarSyncController.instance;
    _phoneSyncListenable?.addListener(_onPhoneSyncChanged);
    try {
      _state = await _loadState();
      if (_permission != null) {
        await _permission.start();
        _allowed = _permission.isAllowed;
      } else {
        _allowed = await _areAllowed();
      }
      _loaded = true;
    } catch (e) {
      debugPrint('[calendar_alerts_controller.dart] Failed to read state: $e');
    }
    notifyListeners();
    await sync();
  }

  void _onPermissionChanged() {
    final permission = _permission;
    if (permission == null) return;
    final allowed = permission.isAllowed;
    final changed = allowed != _allowed;
    _allowed = allowed;
    notifyListeners();
    if (changed) unawaited(sync());
  }

  void _onEvent(FileEvent event) {
    if (event.kind == 'calendar_changed' || event.kind == 'resync') {
      unawaited(sync());
    }
  }

  /// Back in the foreground the person may have changed the phone's
  /// notification setting, and others the calendar.
  Future<void> _onResume() async {
    try {
      final allowed = _permission != null
          ? await _permission.refresh()
          : await _areAllowed();
      if (allowed != _allowed) {
        _allowed = allowed;
        notifyListeners();
      }
    } catch (e) {
      debugPrint('[calendar_alerts_controller.dart] Failed to read: $e');
    }
    await sync();
  }

  void _onSessionChanged() {
    _scheduled = null;
    unawaited(sync());
  }

  void _onPhoneSyncChanged() {
    final paused = pausedForPhoneSync;
    if (paused == _lastPausedForPhoneSync) return;
    _lastPausedForPhoneSync = paused;
    notifyListeners();
    unawaited(sync());
  }

  /// Schedules the alerts for the next [alertDays] days, or cancels them all
  /// when alerts are off, the phone does not allow them, or nobody is signed
  /// in. Never throws. A failed load leaves the alerts already scheduled in
  /// place: a late change beats a missed reminder. One sync runs at a time;
  /// a call during one runs again after it. Does nothing before [start].
  Future<void> sync() async {
    if (!_started) return;
    final running = _syncing;
    if (running != null) {
      _syncAgain = true;
      return running;
    }
    final run = _syncing = _syncLoop();
    try {
      await run;
    } finally {
      _syncing = null;
    }
  }

  Future<void> _syncLoop() async {
    do {
      _syncAgain = false;
      try {
        await _syncOnce();
      } catch (e) {
        debugPrint('[calendar_alerts_controller.dart] Failed to sync: $e');
      }
    } while (_syncAgain);
  }

  Future<void> _syncOnce() async {
    if (!_signedIn || !enabled || !_allowed || pausedForPhoneSync) {
      await _replace(const []);
      return;
    }
    final now = _clock();
    final today = CalendarDates.dateOnly(now);
    final events = await _listEvents(
      today,
      CalendarDates.addDays(today, alertDays + _longestLeadDays + 1),
    );
    await _replace(
      alertsFor(
        events,
        now,
        account: _username(),
        everyone: await _remindEveryone(),
        use24Hour: _use24Hour(),
      ),
    );
  }

  // Without the account's settings, it is reminded of the events that are
  // for it, which it is in any case.
  Future<bool> _remindEveryone() async {
    try {
      return await _loadRemindEveryone();
    } catch (e) {
      debugPrint('[calendar_alerts_controller.dart] Failed to read: $e');
      return false;
    }
  }

  /// Schedules [alerts] and cancels those scheduled before that are not
  /// among them.
  Future<void> _replace(List<LocalAlert> alerts) async {
    final signature = [
      for (final a in alerts) '${a.id}|${a.at}|${a.title}|${a.body}|${a.link}',
    ].join('\n');
    if (signature == _scheduled) return;
    for (final alert in alerts) {
      await _scheduleAlert(alert);
    }
    final kept = {for (final alert in alerts) alert.id};
    for (final id in _state.ids) {
      if (!kept.contains(id)) await _cancelAlert(id);
    }
    _state = (enabled: _state.enabled, asked: _state.asked, ids: [...kept]);
    await _saveState(_state);
    _scheduled = signature;
  }

  /// Asks the phone to let the app show alerts, then syncs. True once they
  /// are allowed.
  Future<bool> requestPermission() async {
    _state = (enabled: _state.enabled, asked: true, ids: _state.ids);
    try {
      await _saveState(_state);
      if (_permission != null) {
        _allowed = await _permission.requestPermission();
      } else {
        await _askPermission();
        _allowed = await _areAllowed();
      }
    } catch (e) {
      debugPrint('[calendar_alerts_controller.dart] Failed to ask: $e');
    }
    notifyListeners();
    await sync();
    return _allowed;
  }

  /// Turns calendar alerts on or off for this device. Turning them on asks
  /// the phone for permission when it does not allow them yet; turning them
  /// off cancels every alert waiting.
  Future<void> setEnabled(bool enabled) async {
    _state = (enabled: enabled, asked: _state.asked, ids: _state.ids);
    notifyListeners();
    try {
      await _saveState(_state);
    } catch (e) {
      debugPrint('[calendar_alerts_controller.dart] Failed to save: $e');
    }
    if (enabled && !_allowed) {
      await requestPermission();
      return;
    }
    await sync();
  }

  /// The alerts for [events]' reminders due after [now] and within
  /// [alertDays] days, the [maxAlerts] soonest, in order: those of the events
  /// [CalendarEvent.remindsAccount] reminds [account] of, all of them with
  /// [everyone].
  static List<LocalAlert> alertsFor(
    Iterable<CalendarEvent> events,
    DateTime now, {
    String? account,
    bool everyone = false,
    bool use24Hour = false,
  }) {
    final today = CalendarDates.dateOnly(now);
    final horizon = now.add(const Duration(days: alertDays));
    final due = [
      // A followed calendar's occurrences come with no reminder.
      for (final item in expandOccurrences(
        events.where((e) => e.remindsAccount(account, everyone: everyone)),
        today,
        CalendarDates.addDays(today, alertDays + _longestLeadDays + 1),
      ))
        if (item.reminderAt case final at?
            when at.isAfter(now) && at.isBefore(horizon))
          (at: at, item: item),
    ]..sort((a, b) => a.at.compareTo(b.at));
    final ids = <int>{};
    return [
      for (final (:at, :item) in due.take(maxAlerts))
        LocalAlert(
          id: _freeId(idFor(item), ids),
          at: at,
          title: '${_titleOf(item)} · ${when(item, at, use24Hour: use24Hour)}',
          body: item.location.trim(),
          link:
              'quark://app'
              '${AppRoutes.calendarView(CalendarView.day, date: item.start)}',
        ),
    ];
  }

  /// [item]'s alert id: the same for the same occurrence on every sync, so
  /// scheduling it again replaces it, and under the morning summary's ids.
  static int idFor(CalendarEventItem item) =>
      (item.eventId.abs() * 1000003 +
          item.start.millisecondsSinceEpoch ~/ Duration.millisecondsPerMinute) %
      _idLimit;

  /// [id], or the next one [taken] does not hold, which it then holds.
  static int _freeId(int id, Set<int> taken) {
    var free = id;
    while (!taken.add(free)) {
      free = (free + 1) % _idLimit;
    }
    return free;
  }

  static String _titleOf(CalendarEventItem item) {
    final title = item.title.trim();
    return title.isEmpty ? 'Event' : title;
  }

  /// When [item] is, said from the moment its alert shows, [at]: "3:00 PM"
  /// later that day, "tomorrow, 3:00 PM", "Fri, Dec 18, 3:00 PM" further
  /// off; an all-day event is "today", "tomorrow" or its date.
  static String when(
    CalendarEventItem item,
    DateTime at, {
    bool use24Hour = false,
  }) {
    final day = CalendarDates.dateOnly(item.start);
    final alertDay = CalendarDates.dateOnly(at);
    final String date;
    if (!day.isAfter(alertDay)) {
      date = item.allDay ? 'today' : '';
    } else if (CalendarDates.isSameDay(
      day,
      CalendarDates.addDays(alertDay, 1),
    )) {
      date = 'tomorrow';
    } else {
      date = CalendarLabels.dayTitleShort(day);
    }
    if (item.allDay) return date;
    final time = CalendarLabels.time(item.start, use24Hour: use24Hour);
    return date.isEmpty ? time : '$date, $time';
  }

  static bool _defaultUse24Hour() =>
      PlatformDispatcher.instance.alwaysUse24HourFormat;

  static String? _appUsername() => AppSettings.instance.username;

  static Future<bool> _appRemindEveryone() async =>
      NewEventRemindersController.remindsEveryoneIn(
        await SettingsService.getMySettings(),
      );

  static ValueListenable<String?> _appSession() =>
      AppSettings.instance.sessionTokenNotifier;

  static ValueListenable<String?> _appActiveHost() =>
      AppSettings.instance.activeHostNotifier;

  static Stream<FileEvent> _appEvents() {
    EventsService.instance.start();
    return EventsService.instance.events;
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    _lifecycle?.dispose();
    _sessionToken?.removeListener(_onSessionChanged);
    _activeHost?.removeListener(_onSessionChanged);
    _permission?.removeListener(_onPermissionChanged);
    _phoneSyncListenable?.removeListener(_onPhoneSyncChanged);
    super.dispose();
  }
}
