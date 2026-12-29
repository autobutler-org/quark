import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart'
    show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
import 'package:quark/controllers/calendar_controller.dart'
    show ListCalendarEventsFn;
import 'package:quark/controllers/followed_calendars_controller.dart';
import 'package:quark/controllers/local_alerts_permission_controller.dart';
import 'package:quark/controllers/new_event_reminders_controller.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/models/calendar_view.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/calendar_service.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/local_alerts.dart';
import 'package:quark/services/morning_summary_prefs.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark/utils/calendar_recurrence.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

typedef ScheduleLocalAlertFn = Future<void> Function(LocalAlert alert);
typedef CancelLocalAlertFn = Future<void> Function(int id);
typedef AskLocalAlertsFn = Future<bool> Function();
typedef LoadMorningSummaryFn = Future<MorningSummarySettings> Function();
typedef SaveMorningSummaryFn =
    Future<void> Function(MorningSummarySettings settings);

/// The morning summary (#4852): once a day, at a time the person picks, the
/// phone says what is on today, "Today: Dentist at 3:00 PM and Ada's recital
/// at 6:30 PM."
///
/// It is the phone's own alert ([LocalAlerts]), one for each of the next
/// [days] mornings, planned from the events the app loads. Each plan replaces
/// the last: on start, whenever the app comes back to the screen, when the
/// Quark says the calendar changed, and when the setting changes. So a
/// morning's summary holds what the app knew the last time it planned, and an
/// event someone adds from another device reaches it only once this phone
/// has opened the app since.
///
/// It lists the events the reminder bar covers: those with a reminder that
/// [CalendarEvent.remindsAccount] reminds the account of (#4857), so the
/// events that are for it, or everyone's when it asked for that in Settings,
/// less a followed calendar the account hides. Both choices are read from
/// the account's settings with each plan. All-day ones come first. A day with
/// none of them gets no alert. Signing out cancels every one.
///
/// Off until turned on, and only on iOS, Android and macOS ([isSupported]).
/// Turning it on asks the phone's permission; a refusal leaves it off and
/// sets [alertsBlocked], which Settings words.
class MorningSummaryController extends ChangeNotifier
    with SafeNotifier, WidgetsBindingObserver {
  MorningSummaryController({
    LocalAlertsPermissionController? permission,
    this.listEvents = CalendarService.listEvents,
    this.loadMySettings = SettingsService.getMySettings,
    this.username = _username,
    this.scheduleAlert = LocalAlerts.schedule,
    this.cancelAlert = LocalAlerts.cancel,
    AskLocalAlertsFn? areAllowed,
    AskLocalAlertsFn? requestPermission,
    this.loadSettings = MorningSummaryPrefs.load,
    this.saveSettings = MorningSummaryPrefs.save,
    this.isSignedIn = _isSignedIn,
    this.use24Hour = _use24Hour,
    bool Function()? isSupported,
    Stream<FileEvent> Function() events = _appEvents,
    this.clock = DateTime.now,
  }) : _permission =
           permission ??
           (areAllowed == null &&
                   requestPermission == null &&
                   isSupported == null
               ? LocalAlertsPermissionController.instance
               : null),
       areAllowed = areAllowed ?? LocalAlerts.areAllowed,
       requestPermission = requestPermission ?? LocalAlerts.requestPermission,
       _eventsSource = events,
       _isSupported = isSupported ?? (() => LocalAlerts.isSupported);

  /// The app's one summary, which Settings shows and `main` starts.
  static final MorningSummaryController instance = MorningSummaryController();

  /// How many mornings ahead it plans, today's included.
  static const int days = 14;

  /// The first alert id the summary uses: a morning's id is this plus its
  /// date as yyyymmdd, so it never meets an event's reminder.
  static const int idBase = 1000000000;

  final LocalAlertsPermissionController? _permission;
  final ListCalendarEventsFn listEvents;
  final LoadMySettingsFn loadMySettings;
  final String? Function() username;
  final ScheduleLocalAlertFn scheduleAlert;
  final CancelLocalAlertFn cancelAlert;
  final AskLocalAlertsFn areAllowed;
  final AskLocalAlertsFn requestPermission;
  final LoadMorningSummaryFn loadSettings;
  final SaveMorningSummaryFn saveSettings;
  final bool Function() isSignedIn;
  final bool Function() use24Hour;
  final DateTime Function() clock;
  final bool Function() _isSupported;
  final Stream<FileEvent> Function() _eventsSource;

  static bool _isSignedIn() => AppSettings.instance.sessionToken != null;

  static bool _use24Hour() => PlatformDispatcher.instance.alwaysUse24HourFormat;

  static String? _username() => AppSettings.instance.username;

  static Stream<FileEvent> _appEvents() => EventsService.instance.events;

  bool _enabled = false;
  int _minuteOfDay = MorningSummaryPrefs.defaultMinuteOfDay;
  bool _alertsBlocked = false;
  bool _isSaving = false;
  Future<void>? _loading;
  bool _hasLoaded = false;
  bool _started = false;
  bool _listeningToPermission = false;
  StreamSubscription<FileEvent>? _events;
  Future<void>? _planning;
  bool _planAgain = false;

  /// Whether this platform can show the summary: iOS, Android and macOS.
  bool get isSupported => _permission?.isSupported ?? _isSupported();

  /// Whether [start] has been called on a supported platform.
  bool get isStarted => _started;

  /// Whether the summary is on for this phone.
  bool get enabled => _enabled;

  /// When it comes, in minutes past midnight.
  int get minuteOfDay => _minuteOfDay;

  /// Whether the phone refuses the app's alerts, so the summary cannot show.
  bool get alertsBlocked {
    final permission = _permission;
    if (permission != null) {
      return permission.isBlocked ||
          (_enabled && permission.hasLoaded && !permission.isAllowed);
    }
    return _alertsBlocked;
  }

  void _listenToPermission() {
    if (_listeningToPermission || _permission == null) return;
    _listeningToPermission = true;
    _permission.addListener(_onPermissionChanged);
  }

  /// Whether a change is being saved.
  bool get isSaving => _isSaving;

  /// Whether the stored settings have loaded.
  bool get hasLoaded => _hasLoaded;

  /// Reads the stored settings, once.
  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    final settings = await loadSettings();
    _enabled = settings.enabled;
    _minuteOfDay = settings.minuteOfDay;
    if (_permission != null) {
      _listenToPermission();
      await _permission.start();
    } else if (_enabled) {
      _alertsBlocked = !await areAllowed();
    }
    _hasLoaded = true;
    notifyListeners();
  }

  /// Plans now and again whenever the session, the calendar or the app's
  /// place on screen changes. Does nothing off iOS, Android and macOS.
  void start() {
    if (_started || !isSupported) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    AppSettings.instance.sessionTokenNotifier.addListener(replan);
    AppSettings.instance.activeHostNotifier.addListener(replan);
    _listenToPermission();
    _events = _eventsSource().listen((event) {
      if (event.kind == 'calendar_changed' || event.kind == 'resync') replan();
    });
    replan();
  }

  void _onPermissionChanged() {
    notifyListeners();
    if (_started) replan();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    // Alerts may have been allowed in the phone's settings meanwhile.
    unawaited(_recheckAllowed());
    replan();
  }

  Future<void> _recheckAllowed() async {
    if (_permission != null) {
      await _permission.refresh();
      _onPermissionChanged();
      return;
    }
    if (!_enabled) return;
    final blocked = !await areAllowed();
    if (blocked == _alertsBlocked) return;
    _alertsBlocked = blocked;
    notifyListeners();
  }

  /// Turns the summary on or off for this phone. Turning it on asks the
  /// phone's permission first, and stays off when refused.
  Future<void> setEnabled(bool on) async {
    await load();
    if (on) {
      final allowed = _permission != null
          ? await _permission.requestPermission()
          : await requestPermission();
      if (!allowed) {
        _alertsBlocked = true;
        notifyListeners();
        return;
      }
    }
    _alertsBlocked = false;
    await _save(enabled: on, minuteOfDay: _minuteOfDay);
  }

  /// Moves the summary to [minuteOfDay] minutes past midnight.
  Future<void> setMinuteOfDay(int minuteOfDay) async {
    await load();
    await _save(enabled: _enabled, minuteOfDay: minuteOfDay);
  }

  Future<void> _save({required bool enabled, required int minuteOfDay}) async {
    _enabled = enabled;
    _minuteOfDay = minuteOfDay;
    _isSaving = true;
    notifyListeners();
    try {
      await saveSettings((enabled: enabled, minuteOfDay: minuteOfDay));
    } finally {
      _isSaving = false;
      notifyListeners();
    }
    await plan();
  }

  /// Plans the coming mornings again, without waiting.
  void replan() => unawaited(plan());

  /// Plans the coming mornings again. A plan asked for while one runs
  /// starts once that one ends, so the last change always wins.
  Future<void> plan() {
    final running = _planning;
    if (running != null) {
      _planAgain = true;
      return running;
    }
    return _planning = _planLoop().whenComplete(() => _planning = null);
  }

  Future<void> _planLoop() async {
    do {
      _planAgain = false;
      await _planOnce();
    } while (_planAgain);
  }

  Future<void> _planOnce() async {
    await load();
    final now = clock();
    final today = CalendarDates.dateOnly(now);
    var alerts = const <LocalAlert>[];
    if (_enabled && isSignedIn()) {
      try {
        final events = await listEvents(
          today,
          CalendarDates.addDays(today, days),
        );
        final settings = await _mySettings();
        alerts = planAlerts(
          events: events,
          hiddenCalendars: FollowedCalendarsController.hiddenIn(settings),
          account: username(),
          everyone: NewEventRemindersController.remindsEveryoneIn(settings),
          now: now,
          minuteOfDay: _minuteOfDay,
          use24Hour: use24Hour(),
        );
      } catch (e) {
        // Out of reach: what is scheduled is still the best the phone knows.
        debugPrint('[morning_summary_controller.dart] plan failed: $e');
        return;
      }
    }
    final byId = {for (final alert in alerts) alert.id: alert};
    for (var i = 0; i < days; i++) {
      final id = idFor(CalendarDates.addDays(today, i));
      final alert = byId[id];
      try {
        await (alert == null ? cancelAlert(id) : scheduleAlert(alert));
      } catch (e) {
        debugPrint('[morning_summary_controller.dart] alert $id failed: $e');
      }
    }
  }

  // Without the account's settings, nothing is hidden: a summary with one
  // event too many beats one that is missing. It still lists only the events
  // that are for the account, which it is reminded of in any case.
  Future<Map<String, dynamic>> _mySettings() async {
    try {
      return await loadMySettings();
    } catch (_) {
      return const {};
    }
  }

  /// The alert id of the morning of [day].
  static int idFor(DateTime day) =>
      idBase + day.year * 10000 + day.month * 100 + day.day;

  /// The alerts for the [days] mornings from [now]'s, at [minuteOfDay]: one
  /// for each morning still ahead whose day holds an event with a reminder.
  /// [events] are the stored events; a followed calendar in
  /// [hiddenCalendars] is left out, and so is an event
  /// [CalendarEvent.remindsAccount] does not remind [account] of, with
  /// [everyone] their choice to be reminded of everyone's events.
  static List<LocalAlert> planAlerts({
    required Iterable<CalendarEvent> events,
    required Set<int> hiddenCalendars,
    required DateTime now,
    required int minuteOfDay,
    String? account,
    bool everyone = false,
    bool use24Hour = false,
  }) {
    final today = CalendarDates.dateOnly(now);
    final items = expandOccurrences(
      events.where(
        (e) =>
            e.reminderMinutes != null &&
            e.remindsAccount(account, everyone: everyone) &&
            !(e.readOnly && hiddenCalendars.contains(e.calendarId)),
      ),
      today,
      CalendarDates.addDays(today, days),
    );
    final alerts = <LocalAlert>[];
    for (var i = 0; i < days; i++) {
      final day = CalendarDates.addDays(today, i);
      final at = DateTime(
        day.year,
        day.month,
        day.day,
        minuteOfDay ~/ 60,
        minuteOfDay % 60,
      );
      if (!at.isAfter(now)) continue;
      final body = summary(onDay(items, day), use24Hour: use24Hour);
      if (body == null) continue;
      alerts.add(
        LocalAlert(
          id: idFor(day),
          at: at,
          title: 'Calendar',
          body: body,
          link:
              'quark://app${AppRoutes.calendarView(CalendarView.day, date: day)}',
        ),
      );
    }
    return alerts;
  }

  /// The occurrences of [items] on [day], all-day ones first and then by
  /// start. A timed one counts on the day it starts; an all-day one on each
  /// of its dates.
  static List<CalendarEventItem> onDay(
    Iterable<CalendarEventItem> items,
    DateTime day,
  ) =>
      [
        for (final item in items)
          if (item.allDay
              ? item.dates.any((d) => CalendarDates.isSameDay(d, day))
              : CalendarDates.isSameDay(item.start, day))
            item,
      ]..sort(
        (a, b) => a.allDay == b.allDay
            ? a.start.compareTo(b.start)
            : (a.allDay ? -1 : 1),
      );

  /// What the summary says about [items], in their order, or null for none:
  /// "Today: Ada's birthday, Dentist at 3:00 PM and Ada's recital at
  /// 6:30 PM." More than three reads "Today: 5 things, starting with Dentist
  /// at 9:00 AM."
  static String? summary(
    List<CalendarEventItem> items, {
    bool use24Hour = false,
  }) {
    if (items.isEmpty) return null;
    String say(CalendarEventItem item) {
      final title = item.title.trim().isEmpty ? '(No title)' : item.title;
      if (item.allDay) return title;
      return '$title at ${CalendarLabels.time(item.start, use24Hour: use24Hour)}';
    }

    if (items.length > 3) {
      return 'Today: ${items.length} things, starting with '
          '${say(items.first)}.';
    }
    final parts = items.map(say).toList();
    final last = parts.removeLast();
    return parts.isEmpty
        ? 'Today: $last.'
        : 'Today: ${parts.join(', ')} and $last.';
  }

  @override
  void dispose() {
    if (_listeningToPermission) {
      _permission?.removeListener(_onPermissionChanged);
      _listeningToPermission = false;
    }
    if (_started) {
      WidgetsBinding.instance.removeObserver(this);
      AppSettings.instance.sessionTokenNotifier.removeListener(replan);
      AppSettings.instance.activeHostNotifier.removeListener(replan);
      unawaited(_events?.cancel());
    }
    super.dispose();
  }
}
