import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:material_ui/material_ui.dart' show GlobalMaterialLocalizations;
import 'package:quark/controllers/calendar_alerts_controller.dart';
import 'package:quark/controllers/calendar_holidays_controller.dart';
import 'package:quark/controllers/followed_calendars_controller.dart';
import 'package:quark/controllers/new_event_reminders_controller.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/models/calendar_holiday.dart';
import 'package:quark/models/calendar_link.dart';
import 'package:quark/models/calendar_move.dart';
import 'package:quark/models/calendar_person.dart';
import 'package:quark/models/calendar_view.dart';
import 'package:quark/models/deleted_calendar_event.dart';
import 'package:quark/models/ical_import_result.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/calendar_service.dart';
import 'package:quark/utils/calendar_recurrence.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

typedef ListCalendarEventsFn =
    Future<List<CalendarEvent>> Function(DateTime from, DateTime to);
typedef ListCalendarHolidaysFn =
    Future<List<CalendarHoliday>> Function(DateTime from, DateTime to);
typedef SaveCalendarEventFn =
    Future<CalendarEvent> Function(
      CalendarEventDraft draft, {
      int? id,
      List<DateTime> excludedStarts,
    });
typedef MoveCalendarEventFn =
    Future<CalendarMoveResult> Function({
      required int id,
      required CalendarMoveScope scope,
      required DateTime occurrenceStart,
      required DateTime start,
      required DateTime end,
    });
typedef DeleteCalendarEventFn = Future<void> Function(int id);
typedef UpdateCalendarEventOccurrenceFn =
    Future<CalendarOccurrenceChange> Function({
      required int id,
      required CalendarSeriesScope scope,
      required DateTime occurrenceStart,
      required CalendarEventDraft draft,
      bool occurrenceAllDay,
      List<DateTime> excludedStarts,
    });
typedef DeleteCalendarEventOccurrenceFn =
    Future<CalendarOccurrenceChange> Function({
      required int id,
      required CalendarSeriesScope scope,
      required DateTime occurrenceStart,
      bool occurrenceAllDay,
    });
typedef ListDeletedCalendarEventsFn =
    Future<List<DeletedCalendarEvent>> Function();
typedef RestoreCalendarEventFn = Future<CalendarEvent> Function(int id);
typedef ListCalendarPeopleFn = Future<List<CalendarPerson>> Function();
typedef LoadCalendarLinkFn = Future<CalendarLink> Function();
typedef TurnOffCalendarLinkFn = Future<void> Function();
typedef DownloadICalFn = Future<Uint8List> Function();
typedef ImportICalFn = Future<ICalImportResult> Function(Uint8List bytes);

/// The weekday [locale]'s weeks start on (#2539): what Flutter's
/// `MaterialLocalizations.firstDayOfWeekIndex` says for it, so Sunday for
/// en-US, Monday for de-DE or en-GB, Saturday for fa-IR.
///
/// The app's own localizations resolve every device to plain English, which
/// would make every week start on Sunday, so this asks about the device's
/// locale directly. A language Flutter has no localizations for gets
/// `CalendarDates.defaultFirstWeekday`, Sunday.
int firstWeekdayForLocale(Locale locale) {
  // Language and region only: they decide the week, and the delegate rejects
  // a script code in a form intl does not use.
  final plain = Locale(locale.languageCode, locale.countryCode);
  const delegate = GlobalMaterialLocalizations.delegate;
  if (!delegate.isSupported(plain)) return CalendarDates.defaultFirstWeekday;
  int? index;
  // Material's delegate answers with a SynchronousFuture, so `then` runs
  // before this returns.
  unawaited(delegate.load(plain).then((l) => index = l.firstDayOfWeekIndex));
  return CalendarDates.firstWeekdayFromIndex(index);
}

/// State behind the Calendar page (#1144): which view and date are on show,
/// the events in that span expanded into occurrences, what is next for
/// Upcoming, and which reminder is due.
///
/// Two ranges load independently: the one the view shows, and the next seven
/// days from today for the reminder bar, so a due reminder shows whichever
/// month is on screen. Saving or deleting reloads both but never moves the
/// view (#320): an event made in November leaves November on screen.
///
/// Upcoming has no fixed span (#4860): it lists the next [upcomingPageSize]
/// occurrences, looking as far as [lookaheadDays] ahead, and [showMoreUpcoming]
/// adds as many again. It pages the range list in growing chunks, each well
/// inside the Quark's 400-day limit, and stops once it has enough. An empty
/// List week looks ahead the same way for [nextAfterWeek].
///
/// A drag or a key press on the timeline goes through [reschedule] for a
/// one-off event (#2526) and [move] for a repeating one (#3215). Both show
/// the event at its new times at once and save behind that, so it does not
/// jump back while the save is on its way. [undo] puts the last of those
/// back, which is what Ctrl+Z and the snackbar share.
///
/// It can narrow everything it shows to one person's events (#2544): those
/// for the signed-in person with [mineOnly], or for a named person with
/// [person], picked from [people]. An event is someone's when it is for them,
/// for everyone, or names nobody and they added it (#4835). The calendar
/// stays shared, so this is a filter over what every account can see anyway.
///
/// Every signed-in account lists the household's [people] (#4835): the
/// person filter and the event form's **Who** row offer them, and a new
/// event starts out for the person making it. With one account there is
/// nobody to choose between, so [hasHousehold] is false, the page hides both,
/// and events show no avatars.
///
/// Events of a followed calendar come with the rest (#4885). They are
/// read-only: [reschedule] and [move] leave them where they are, and those
/// of a calendar the account hid in [followed] leave every view.
///
/// A new event starts with the reminder the account chose in Settings
/// (#4850), read through [newEventReminders]: [newEventAt], [newAllDayEventOn]
/// and [newEvent] build its draft. A saved event's reminder is its own.
///
/// Weeks and month rows start on [firstWeekday], which the page sets from the
/// device locale through [show]; the span it loads and the grid it draws both
/// come from [days], so they always agree (#2539).
class CalendarController extends ChangeNotifier with SafeNotifier {
  CalendarController({
    this.listEvents = CalendarService.listEvents,
    this.listHolidays = CalendarService.listHolidays,
    this.saveEvent = CalendarService.saveEvent,
    this.moveEvent = CalendarService.moveEvent,
    this.deleteEvent = CalendarService.deleteEvent,
    this.updateEventOccurrence = CalendarService.updateEventOccurrence,
    this.deleteEventOccurrence = CalendarService.deleteEventOccurrence,
    this.listDeletedEvents = CalendarService.listDeletedEvents,
    this.restoreEvent = CalendarService.restoreEvent,
    this.listPeople = CalendarService.listPeople,
    this.loadCalendarLink = CalendarService.calendarLink,
    this.makeCalendarLink = CalendarService.makeCalendarLink,
    this.turnOffCalendarLink = CalendarService.turnOffCalendarLink,
    this.downloadICalFile = CalendarService.downloadICal,
    this.importICalFile = CalendarService.importICal,
    this.canListPeople = _isSignedIn,
    this.currentUsername = _username,
    this.clock = DateTime.now,
    this.syncAlerts = _syncAlerts,
    FollowedCalendarsController? followed,
    CalendarHolidaysController? holidays,
    NewEventRemindersController? newEventReminders,
  }) : followed = followed ?? FollowedCalendarsController(),
       holidays = holidays ?? CalendarHolidaysController(),
       newEventReminders = newEventReminders ?? NewEventRemindersController(),
       _anchor = CalendarDates.dateOnly(clock()),
       _now = clock() {
    this.followed
      ..onEventsChanged = _reloadEvents
      ..addListener(notifyListeners);
    this.holidays
      ..onHolidaysChanged = _loadHolidays
      ..addListener(notifyListeners);
    // Whose reminders the bar shows follows the account's choice (#4857).
    this.newEventReminders.addListener(notifyListeners);
  }

  /// The calendars the household follows, and which the signed-in account
  /// hides (#4885). Their events leave every view while hidden.
  final FollowedCalendarsController followed;

  /// Household public holiday selection and this account's personal
  /// **Show holidays** toggle (#4887).
  final CalendarHolidaysController holidays;

  /// The account's calendar reminder choices: the reminder a new event
  /// starts with (#4850), and whether the reminder bar covers everyone's
  /// events (#4857).
  final NewEventRemindersController newEventReminders;

  final ListCalendarEventsFn listEvents;
  final ListCalendarHolidaysFn listHolidays;
  final SaveCalendarEventFn saveEvent;
  final MoveCalendarEventFn moveEvent;
  final DeleteCalendarEventFn deleteEvent;
  final UpdateCalendarEventOccurrenceFn updateEventOccurrence;
  final DeleteCalendarEventOccurrenceFn deleteEventOccurrence;

  /// Lists soft-deleted events kept for 30 days (#4828).
  final ListDeletedCalendarEventsFn listDeletedEvents;

  /// Restores a soft-deleted event by id (#4828).
  final RestoreCalendarEventFn restoreEvent;

  /// Reads the calendar link's state (#4872).
  final LoadCalendarLinkFn loadCalendarLink;

  /// Makes a new calendar link, replacing the old one.
  final LoadCalendarLinkFn makeCalendarLink;

  /// Turns the calendar link off.
  final TurnOffCalendarLinkFn turnOffCalendarLink;
  final DownloadICalFn downloadICalFile;
  final ImportICalFn importICalFile;

  /// Lists the household's accounts with their calendar colors (#4838) and
  /// pictures: whom an event can be for and the calendar narrowed to.
  final ListCalendarPeopleFn listPeople;

  /// Whether there is an account signed in to list them for.
  final bool Function() canListPeople;

  /// The signed-in account's username, whose color **My events** wears.
  final String? Function() currentUsername;
  final DateTime Function() clock;

  /// Brings the phone's own alerts in step with the calendar (#4845), each
  /// time it loads or refreshes.
  final Future<void> Function() syncAlerts;

  static bool _isSignedIn() => AppSettings.instance.sessionToken != null;
  static String? _username() => AppSettings.instance.username;

  static Future<void> _syncAlerts() => CalendarAlertsController.instance.sync();

  int _firstWeekday = CalendarDates.defaultFirstWeekday;

  /// The weekday a week and a month row start on.
  int get firstWeekday => _firstWeekday;

  /// How many days the reminder bar looks ahead, today included.
  static const int reminderDays = 7;

  /// How many occurrences Upcoming shows at first, and how many more each
  /// [showMoreUpcoming] adds.
  static const int upcomingPageSize = 20;

  /// How far ahead Upcoming and [nextAfterWeek] look, in days.
  static const int lookaheadDays = 365;

  /// The first chunk a look-ahead loads, in days. Each next one is twice as
  /// long, so a year takes at most four requests.
  static const int _firstChunkDays = 31;

  CalendarView _view = CalendarView.week;
  DateTime _anchor;
  DateTime _now;
  Timer? _ticker;

  List<CalendarEvent> _viewEvents = const [];
  List<CalendarEvent> _reminderEvents = const [];
  List<CalendarHoliday> _viewHolidays = const [];
  List<CalendarHoliday> _upcomingHolidays = const [];
  _Lookahead? _upcoming;
  int _upcomingLimit = upcomingPageSize;
  bool _loadingMore = false;
  _Lookahead? _next;
  bool _viewLoaded = false;
  bool _isLoading = false;
  Object? _error;
  int _generation = 0;
  final Set<String> _dismissed = {};
  bool _mineOnly = false;
  String? _person;
  List<CalendarPerson> _household = const [];

  // Events a move has changed whose save and reload have not come back,
  // by id: what the views show in place of the loaded event until they do.
  final Map<int, CalendarEvent> _moved = {};

  // One-offs and new series a move is showing before the save comes back.
  final List<CalendarEvent> _pending = [];

  // Created events an undo is hiding until the reload drops them.
  final Set<int> _hidden = {};

  // Ids for [_pending] events. Negative, so they never match a stored id.
  int _tempId = 0;

  // The last completed move or delete. The next one replaces it: undo is one
  // step.
  _UndoStep? _undo;

  /// Whether the pending undo step is a delete rather than a move.
  bool get isDeleteUndo => _undo is _UndoDelete;

  // The last save a move queued, so the next one waits its turn.
  Future<void> _saves = Future.value();

  /// Whether only the signed-in person's events are shown.
  bool get mineOnly => _mineOnly;

  /// The one person whose events are shown, or null. Unused while [mineOnly].
  String? get person => _mineOnly ? null : _person;

  /// The household's active accounts, by username (#4835). Empty until
  /// loaded, and when they cannot be.
  List<CalendarPerson> get household => _household;

  /// The household's usernames, in order: whom the person filter and the
  /// **Who** row offer.
  List<String> get people => [for (final p in _household) p.username];

  /// Whether there is more than one person to choose between. Without it
  /// the filter and the **Who** row are left out, and events show no
  /// avatars.
  bool get hasHousehold => _household.length > 1;

  /// Each account's calendar color by username (#4838): the filter's legend.
  /// Empty until loaded, and when it cannot be.
  Map<String, int> get personColors => {
    for (final p in _household) p.username: p.colorIndex,
  };

  /// The signed-in account's calendar color, or null while unknown.
  int? get myColor => personColors[currentUsername()];

  /// Whether [event] passes the filter.
  bool _shows(CalendarEvent event) {
    if (event.readOnly && followed.isHidden(event.calendarId)) return false;
    if (_mineOnly) return event.forMe;
    final person = _person;
    return person == null || event.isFor(person);
  }

  /// [events]' occurrences from [from] to [to], with avatars when there is
  /// a household to tell apart.
  List<CalendarEventItem> _expand(
    Iterable<CalendarEvent> events,
    DateTime from,
    DateTime to,
  ) => expandOccurrences(events, from, to, showPeople: hasHousehold);

  /// The events of [events] to show: those passing the filter, each where a
  /// move last put it, plus a move's one-off or new series that is not saved
  /// yet.
  Iterable<CalendarEvent> _shown(Iterable<CalendarEvent> events) sync* {
    final seen = <int>{};
    for (final event in events) {
      final shown = _moved[event.id] ?? event;
      if (_hidden.contains(event.id) || !_shows(shown)) continue;
      seen.add(event.id);
      yield shown;
    }
    for (final extra in _pending) {
      if (_hidden.contains(extra.id) ||
          !_shows(extra) ||
          seen.contains(extra.id)) {
        continue;
      }
      yield extra;
    }
  }

  /// The view on show.
  CalendarView get view => _view;

  /// The date the view is built around: the day for Day, any date in the
  /// week or month otherwise.
  DateTime get anchor => _anchor;

  /// The current time, advanced every minute while [startClock] runs.
  DateTime get now => _now;

  /// Today's date.
  DateTime get today => CalendarDates.dateOnly(_now);

  /// Whether a load is in flight.
  bool get isLoading => _isLoading;

  /// Whether nothing has loaded yet for the view on show.
  bool get isInitialLoad => !_viewLoaded;

  /// Why the last load failed, or null. The page words it with `Errors`.
  Object? get error => _error;

  /// The dates the view spans: one for Day, a week for Week and List, the
  /// month grid's whole weeks, or today for Upcoming, which runs on from it.
  List<DateTime> get days => switch (_view) {
    CalendarView.day ||
    CalendarView.upcoming => [_view == CalendarView.day ? _anchor : today],
    CalendarView.week || CalendarView.list => CalendarDates.weekOf(
      _anchor,
      firstWeekday: firstWeekday,
    ),
    CalendarView.month => CalendarDates.monthGrid(
      _anchor,
      firstWeekday: firstWeekday,
    ),
  };

  /// The occurrences in the view's span.
  List<CalendarEventItem> get occurrences {
    final span = days;
    return _expand(
      _shown(_viewEvents),
      span.first,
      CalendarDates.addDays(span.last, 1),
    );
  }

  /// Read-only public holidays in the view's span (#4887). Empty when the
  /// household turned holidays off or this account hid them.
  List<CalendarHolidayItem> get viewHolidays =>
      holidays.visible ? [for (final h in _viewHolidays) h.toItem()] : const [];

  /// Read-only public holidays for annotating day headers in Upcoming (#4887).
  /// Empty when holidays are off or hidden.
  List<CalendarHolidayItem> get upcomingHolidays => holidays.visible
      ? [for (final h in _upcomingHolidays) h.toItem()]
      : const [];

  /// The next occurrences from now, at most [upcomingPageSize] of them per
  /// page shown, under the dates they fall on; dates with nothing are left
  /// out. Timed events already over are left out, and a daily series shows
  /// only its next occurrence, so it cannot fill the list.
  List<CalendarDayEvents> get upcoming {
    final ahead = _upcoming;
    if (ahead == null) return const [];
    final items = _upcomingFrom(ahead).take(_upcomingLimit);
    final groups = <DateTime, List<CalendarEventItem>>{};
    for (final item in items) {
      final start = CalendarDates.dateOnly(item.start);
      groups
          .putIfAbsent(start.isBefore(today) ? today : start, () => [])
          .add(item);
    }
    return [
      for (final MapEntry(:key, :value) in groups.entries)
        CalendarDayEvents(day: key, events: value),
    ];
  }

  /// Whether Upcoming holds more occurrences than it shows.
  bool get hasMoreUpcoming {
    final ahead = _upcoming;
    return ahead != null && _upcomingFrom(ahead).length > _upcomingLimit;
  }

  /// Whether [showMoreUpcoming] is loading.
  bool get isLoadingMoreUpcoming => _loadingMore;

  /// [ahead]'s occurrences in Upcoming's order: by date, all-day ones first,
  /// then by start, each daily series once.
  List<CalendarEventItem> _upcomingFrom(_Lookahead ahead) {
    final seenDaily = <int>{};
    return [
      for (final item in _sorted(
        _expand(_shown(ahead.events.values), today, ahead.end),
      ))
        if ((item.allDay || item.end.isAfter(_now)) &&
            (item.repeat != CalendarRepeat.daily ||
                item.repeatInterval != 1 ||
                seenDaily.add(item.eventId)))
          item,
    ];
  }

  /// The first occurrence after the List week, when the week has none and
  /// there is one within [lookaheadDays]; null otherwise, or while it is
  /// still being looked for.
  CalendarEventItem? get nextAfterWeek {
    final ahead = _next;
    if (_view != CalendarView.list ||
        ahead == null ||
        ahead.from != _afterSpan ||
        occurrences.isNotEmpty) {
      return null;
    }
    return _firstFrom(ahead);
  }

  CalendarEventItem? _firstFrom(_Lookahead ahead) => _sorted(
    _expand(_shown(ahead.events.values), ahead.from, ahead.end),
  ).firstOrNull;

  /// The date after the view's span.
  DateTime get _afterSpan => CalendarDates.addDays(days.last, 1);

  /// [items] by date, all-day ones first on a date, then by start.
  static List<CalendarEventItem> _sorted(List<CalendarEventItem> items) =>
      items..sort((a, b) {
        final byDay = CalendarDates.dateOnly(
          a.start,
        ).compareTo(CalendarDates.dateOnly(b.start));
        if (byDay != 0) return byDay;
        return a.allDay == b.allDay
            ? a.start.compareTo(b.start)
            : (a.allDay ? -1 : 1);
      });

  /// The view's dates, each with its occurrences: what List shows (#4231).
  List<CalendarDayEvents> get agenda => _byDay(days, occurrences);

  /// [items] grouped under each of [dates], all-day ones first and then by
  /// start. An item spanning several dates is under each of them.
  static List<CalendarDayEvents> _byDay(
    List<DateTime> dates,
    List<CalendarEventItem> items,
  ) => [
    for (final day in dates)
      CalendarDayEvents(
        day: day,
        events:
            [
              for (final item in items)
                if (item.dates.any((d) => CalendarDates.isSameDay(d, day)))
                  item,
            ]..sort(
              (a, b) => a.allDay == b.allDay
                  ? a.start.compareTo(b.start)
                  : (a.allDay ? -1 : 1),
            ),
      ),
  ];

  /// The soonest reminder that is due and not dismissed, or null.
  /// It looks [reminderDays] ahead whatever Upcoming has loaded, and covers
  /// the events [CalendarEvent.remindsAccount] reminds the signed-in account
  /// of (#4857): those that are for it, or every one when it asked for
  /// everyone's in Settings ([NewEventRemindersController.remindEveryone]).
  CalendarEventItem? get dueReminder {
    final me = currentUsername();
    final everyone = newEventReminders.remindEveryone;
    for (final item in _expand(
      _shown(
        _reminderEvents,
      ).where((e) => e.remindsAccount(me, everyone: everyone)),
      today,
      CalendarDates.addDays(today, reminderDays),
    )) {
      if (_dismissed.contains(item.key) ||
          !(item.allDay || item.end.isAfter(_now))) {
        continue;
      }
      if (CalendarReminders.isDue(item, _now)) return item;
    }
    return null;
  }

  /// The stored event [id], from whichever range holds it.
  CalendarEvent? eventById(int id) {
    for (final event in [
      ..._viewEvents,
      ..._reminderEvents,
      ...?_upcoming?.events.values,
      ...?_next?.events.values,
    ]) {
      if (event.id == id) return event;
    }
    return null;
  }

  /// The date one span before [anchor]: a day, a week or a month back.
  DateTime get previousAnchor => _step(-1);

  /// The date one span after [anchor].
  DateTime get nextAnchor => _step(1);

  DateTime _step(int direction) => switch (_view) {
    CalendarView.day => CalendarDates.addDays(_anchor, direction),
    CalendarView.week ||
    CalendarView.list => CalendarDates.addDays(_anchor, 7 * direction),
    // The same day of the month, the selected date on a phone (#4862), or
    // the month's last where it is shorter, so the 31st never skips one.
    CalendarView.month => DateTime(
      _anchor.year,
      _anchor.month + direction,
      math.min(
        _anchor.day,
        DateTime(_anchor.year, _anchor.month + direction + 1, 0).day,
      ),
    ),
    CalendarView.upcoming => _anchor,
  };

  /// Shows [view] around [anchor], narrowed to the signed-in person's events
  /// with [mineOnly] or to [person]'s, with weeks starting on [firstWeekday]
  /// when given, loading its span when it changed. Changing only the filter
  /// loads nothing for the span: it narrows what is loaded, though Upcoming
  /// and an empty List week may look further ahead for what it lets through.
  Future<void> show(
    CalendarView view,
    DateTime anchor, {
    bool mineOnly = false,
    String? person,
    int? firstWeekday,
  }) async {
    final date = CalendarDates.dateOnly(anchor);
    final before = days;
    _view = view;
    _anchor = date;
    _firstWeekday = firstWeekday ?? _firstWeekday;
    _mineOnly = mineOnly;
    _person = person;
    final after = days;
    final sameSpan =
        _viewLoaded &&
        before.first == after.first &&
        before.last == after.last &&
        (view != CalendarView.upcoming || _upcoming != null);
    if (!sameSpan) _upcomingLimit = upcomingPageSize;
    notifyListeners();
    if (!sameSpan) {
      await _loadView();
    } else {
      await _lookFurther();
    }
  }

  /// Loads the view's span and the reminder bar's days again, and brings the
  /// phone's alerts in step.
  Future<void> refresh() async {
    _now = clock();
    await Future.wait([
      _loadView(),
      _loadReminders(),
      _loadPeople(),
      followed.load(),
      holidays.load(),
      newEventReminders.load(),
      syncAlerts(),
    ]);
  }

  /// Who a new event is for: the person making it (#4835).
  List<String> get _forMe => [?currentUsername()];

  /// A new timed event from [start], with the account's reminder for one,
  /// for the person making it.
  CalendarEventDraft newEventAt(DateTime start) => CalendarEventDraft.at(
    start,
    reminderMinutes: newEventReminders.value.timed,
  ).copyWith(people: _forMe);

  /// A new all-day event on [day], with the account's reminder for one, for
  /// the person making it.
  CalendarEventDraft newAllDayEventOn(DateTime day) =>
      CalendarEventDraft.allDayOn(
        day,
        reminderMinutes: newEventReminders.value.allDay,
      ).copyWith(people: _forMe);

  /// A new event from the bar's button: the next whole hour when the view
  /// is on today or Upcoming, 9 AM on the date on show otherwise.
  CalendarEventDraft newEvent() {
    if (CalendarDates.isSameDay(_anchor, _now) ||
        _view == CalendarView.upcoming) {
      return newEventAt(
        DateTime(_now.year, _now.month, _now.day, _now.hour + 1),
      );
    }
    return newEventAt(DateTime(_anchor.year, _anchor.month, _anchor.day, 9));
  }

  /// Loads the view's span and the reminder bar's days again, after a followed
  /// calendar's events changed.
  Future<void> _reloadEvents() async {
    await Future.wait([_loadView(), _loadReminders()]);
  }

  /// Shows [upcomingPageSize] more of Upcoming, loading further ahead when
  /// what is loaded runs out. A failure is reported like any other load's.
  Future<void> showMoreUpcoming() async {
    final ahead = _upcoming;
    if (ahead == null || _loadingMore) return;
    _upcomingLimit += upcomingPageSize;
    _loadingMore = true;
    notifyListeners();
    try {
      await _extend(ahead, () => _upcomingFrom(ahead).length > _upcomingLimit);
    } catch (e) {
      _error = e;
    } finally {
      _loadingMore = false;
      notifyListeners();
    }
  }

  Future<void> _loadPeople() async {
    if (!canListPeople()) return;
    try {
      _household = await listPeople();
      notifyListeners();
    } catch (_) {
      // The household is a help, not the calendar: without it the filter
      // and the Who row stay hidden, and a new event is still the maker's.
    }
  }

  Future<void> _loadView() async {
    final generation = ++_generation;
    final span = days;
    _isLoading = true;
    notifyListeners();
    try {
      if (_view == CalendarView.upcoming) {
        final ahead = _Lookahead(
          today,
          CalendarDates.addDays(today, lookaheadDays),
        );
        await _extend(
          ahead,
          () => _upcomingFrom(ahead).length > _upcomingLimit,
        );
        if (generation != _generation) return;
        _upcoming = ahead;
      } else {
        final events = await listEvents(
          span.first,
          CalendarDates.addDays(span.last, 1),
        );
        if (generation != _generation) return;
        _viewEvents = events;
      }
      _viewLoaded = true;
      _error = null;
    } catch (e) {
      if (generation != _generation) return;
      _error = e;
    } finally {
      if (generation == _generation) {
        _isLoading = false;
        notifyListeners();
      }
    }
    if (generation == _generation) {
      unawaited(_loadHolidays());
    }
    if (generation == _generation && _view == CalendarView.list) {
      _next = null;
      await _lookFurther();
    }
  }

  /// Loads read-only public holidays for the current view span (or Upcoming's
  /// lookahead window). Failures stay silent so holidays never block the
  /// household's own events.
  Future<void> _loadHolidays() async {
    if (!holidays.isAvailable) return;
    try {
      if (_view == CalendarView.upcoming) {
        final loaded = await listHolidays(
          today,
          CalendarDates.addDays(today, lookaheadDays),
        );
        _upcomingHolidays = loaded;
      } else {
        final span = days;
        final loaded = await listHolidays(
          span.first,
          CalendarDates.addDays(span.last, 1),
        );
        _viewHolidays = loaded;
      }
      notifyListeners();
    } catch (_) {
      // Holidays are quiet background context; keep what was shown and never
      // surface a holiday fetch error over household events.
    }
  }

  Future<void> _loadReminders() async {
    try {
      _reminderEvents = await listEvents(
        today,
        CalendarDates.addDays(today, reminderDays),
      );
      notifyListeners();
    } catch (_) {
      // The view's own load reports the failure; the bar keeps what it had.
    }
  }

  /// Loads further ahead when the filter leaves Upcoming short of a page, or
  /// a List week empty with no next event found yet.
  Future<void> _lookFurther() async {
    try {
      final upcoming = _upcoming;
      if (_view == CalendarView.upcoming && upcoming != null) {
        await _extend(
          upcoming,
          () => _upcomingFrom(upcoming).length > _upcomingLimit,
        );
      }
      if (_view != CalendarView.list ||
          !_viewLoaded ||
          occurrences.isNotEmpty) {
        return;
      }
      final from = _afterSpan;
      var ahead = _next;
      if (ahead == null || ahead.from != from) {
        ahead = _next = _Lookahead(
          from,
          CalendarDates.addDays(from, lookaheadDays),
        );
      }
      final next = ahead;
      await _extend(next, () => _firstFrom(next) != null);
    } catch (_) {
      // Upcoming keeps what it has, and an empty week goes without its link
      // to the next event; the view's own load reports a failure.
    }
  }

  /// Loads [ahead] chunk by chunk until [enough] is true or it reaches its
  /// end. A call while a chunk is loading waits for it rather than asking
  /// for the same range twice. Throws what the load threw.
  Future<void> _extend(_Lookahead ahead, bool Function() enough) async {
    while (!ahead.complete && !enough()) {
      final busy = ahead.busy;
      if (busy != null) {
        await busy;
        continue;
      }
      final from = ahead.end;
      final chunkEnd = CalendarDates.addDays(from, ahead.chunkDays);
      final to = chunkEnd.isBefore(ahead.until) ? chunkEnd : ahead.until;
      final load = listEvents(from, to);
      ahead.busy = load;
      try {
        // A series or a long event can come back in more than one chunk.
        for (final event in await load) {
          ahead.events[event.id] = event;
        }
        ahead.end = to;
        ahead.chunkDays *= 2;
      } finally {
        ahead.busy = null;
      }
      notifyListeners();
    }
  }

  /// Saves [draft] as a new event, or over event [id], then reloads without
  /// moving the view. Throws what the save threw, for the editor to word.
  ///
  /// A series keeps the starts it skips. A one-off has none. Editing the
  /// series' first start in the form does not shift those skipped starts.
  Future<void> save(CalendarEventDraft draft, {int? id}) async {
    if (draft.hasUnknownRepeat) return;
    final kept = id == null || draft.repeat == CalendarRepeat.none
        ? const <DateTime>[]
        : eventById(id)?.excludedStarts ?? const [];
    await saveEvent(draft, id: id, excludedStarts: kept);
    await refresh();
  }

  /// Saves edits to [occurrence] of a repeating event with [scope] (#4818).
  ///
  /// Updates the views immediately with the scoped preview and reverts if the
  /// request fails. Reloads without moving the view on success.
  Future<void> saveOccurrence(
    CalendarEventItem occurrence,
    CalendarEventDraft draft,
    CalendarSeriesScope scope,
  ) async {
    if (draft.hasUnknownRepeat) return;
    final event = _moved[occurrence.eventId] ?? eventById(occurrence.eventId);
    if (event == null || event.readOnly) return;
    final isFirst = _isFirstOccurrence(event, occurrence);
    final effective = scope == CalendarSeriesScope.following && isFirst
        ? CalendarSeriesScope.all
        : scope;
    final wireDraft = effective == CalendarSeriesScope.all
        ? _carriedDraftForSeries(event, occurrence, draft)
        : draft;
    final wireExcluded = effective == CalendarSeriesScope.all
        ? _carriedExclusions(event, occurrence, draft)
        : const <DateTime>[];
    final preview = _previewSave(
      event,
      occurrence,
      draft,
      wireDraft,
      wireExcluded,
      effective,
    );
    _moved[event.id] = preview.series;
    final pending = preview.created;
    if (pending != null) _pending.add(pending);
    notifyListeners();
    try {
      await updateEventOccurrence(
        id: event.id,
        scope: scope,
        occurrenceStart: occurrence.start,
        draft: wireDraft,
        occurrenceAllDay: event.allDay,
        excludedStarts: wireExcluded,
      );
    } on Object {
      if (identical(_moved[event.id], preview.series)) _moved.remove(event.id);
      if (pending != null) _pending.remove(pending);
      notifyListeners();
      rethrow;
    }
    await refresh();
    if (identical(_moved[event.id], preview.series)) _moved.remove(event.id);
    if (pending != null) _pending.remove(pending);
    notifyListeners();
  }

  /// Deletes [occurrence] of a repeating event with [scope] (#4818).
  ///
  /// Updates the views immediately with the scoped preview and reverts if the
  /// request fails. Reloads without moving the view on success.
  Future<void> deleteOccurrence(
    CalendarEventItem occurrence,
    CalendarSeriesScope scope,
  ) async {
    final event = _moved[occurrence.eventId] ?? eventById(occurrence.eventId);
    if (event == null || event.readOnly) return;
    final isFirst = _isFirstOccurrence(event, occurrence);
    final effective = scope == CalendarSeriesScope.following && isFirst
        ? CalendarSeriesScope.all
        : scope;
    CalendarEvent? previewSeries;
    switch (effective) {
      case CalendarSeriesScope.all:
        _hidden.add(event.id);
      case CalendarSeriesScope.one:
        previewSeries = event.copyWith(
          excludedStarts: [
            ...event.excludedStarts,
            _occurrenceInstant(occurrence.start, allDay: event.allDay),
          ],
        );
        _moved[event.id] = previewSeries;
      case CalendarSeriesScope.following:
        final day = CalendarDates.dateOnly(occurrence.start);
        final prev = DateTime.utc(day.year, day.month, day.day - 1);
        final at = _occurrenceInstant(occurrence.start, allDay: event.allDay);
        previewSeries = event.copyWith(
          repeatUntil: prev,
          excludedStarts: [
            for (final skipped in event.excludedStarts)
              if (skipped.toUtc().isBefore(at)) skipped,
          ],
        );
        _moved[event.id] = previewSeries;
    }
    notifyListeners();
    try {
      await deleteEventOccurrence(
        id: event.id,
        scope: scope,
        occurrenceStart: occurrence.start,
        occurrenceAllDay: event.allDay,
      );
    } on Object {
      if (previewSeries == null) {
        _hidden.remove(event.id);
      } else if (identical(_moved[event.id], previewSeries)) {
        _moved.remove(event.id);
      }
      notifyListeners();
      rethrow;
    }
    await refresh();
    if (previewSeries == null) {
      _hidden.remove(event.id);
    } else if (identical(_moved[event.id], previewSeries)) {
      _moved.remove(event.id);
    }
    notifyListeners();
  }

  /// Moves the occurrence [item] to run from [start] to [end]: a drag or a
  /// key press on a one-off event (#2526).
  ///
  /// The stored event moves as far as the occurrence did, as many dates and
  /// to the same times of day. The views show the move at once. The save
  /// follows, after any move asked before it so the last one asked is the
  /// last one saved, and the reload after the save. Throws what the save
  /// threw, with the event back where the Quark has it. A repeating event
  /// goes through [move] instead, which asks the Quark to move one
  /// occurrence, the ones after it, or the series. An event of a followed
  /// calendar stays where it is (#4885).
  Future<void> reschedule(
    CalendarEventItem item,
    DateTime start,
    DateTime end,
  ) async {
    final event = _moved[item.eventId] ?? eventById(item.eventId);
    if (event == null ||
        event.readOnly ||
        event.repeat == CalendarRepeat.unknown) {
      return;
    }
    final draft = event.toDraft();
    final moved = draft.copyWith(
      start: _carried(draft.start, item.start, start),
      end: _carried(draft.end, item.end, end),
    );
    final shown = event
        .movedTo(moved.start, moved.end)
        .copyWith(
          excludedStarts: _shift(event.excludedStarts, item.start, start),
        );
    _moved[event.id] = shown;
    notifyListeners();
    final save = _saves.then(
      (_) =>
          saveEvent(moved, id: event.id, excludedStarts: shown.excludedStarts),
    );
    _saves = save.then((_) {}, onError: (_) {});
    try {
      await save;
      _undo = _UndoMove(event, null);
    } finally {
      // A later move of the same event shows until its own save is back.
      if (identical(_moved[event.id], shown)) {
        await refresh();
        if (identical(_moved[event.id], shown)) _moved.remove(event.id);
        notifyListeners();
      }
    }
  }

  /// Moves the occurrence [item] of a repeating event to run from [start] to
  /// [end], for [scope] (#3215).
  ///
  /// The views show the move at once: one occurrence leaves a gap and a
  /// one-off, the ones after it end the series the day before and start a
  /// new one, and the whole series shifts. Moving the first occurrence and
  /// the ones after it is the whole series, since a series cannot end before
  /// it starts. The save follows, then the reload. Throws what the save
  /// threw, with the event back where the Quark has it. An event of a
  /// followed calendar stays where it is (#4885).
  Future<void> move(
    CalendarEventItem item,
    DateTime start,
    DateTime end,
    CalendarMoveScope scope,
  ) async {
    final event = _moved[item.eventId] ?? eventById(item.eventId);
    if (event == null ||
        event.readOnly ||
        event.repeat == CalendarRepeat.unknown) {
      return;
    }
    final effective =
        scope == CalendarMoveScope.following &&
            _sameMinute(item.start, event.localStart)
        ? CalendarMoveScope.all
        : scope;
    final preview = _preview(event, item, start, end, effective);
    _moved[event.id] = preview.series;
    final pending = preview.created;
    if (pending != null) _pending.add(pending);
    notifyListeners();
    final save = _saves.then(
      (_) => moveEvent(
        id: event.id,
        scope: scope,
        occurrenceStart: item.start,
        start: start,
        end: end,
      ),
    );
    _saves = save.then((_) {}, onError: (_) {});
    try {
      final result = await save;
      _undo = _UndoMove(event, result.created?.id);
    } on Object {
      if (identical(_moved[event.id], preview.series)) _moved.remove(event.id);
      if (pending != null) _pending.remove(pending);
      notifyListeners();
      rethrow;
    } finally {
      if (identical(_moved[event.id], preview.series)) {
        await refresh();
        if (identical(_moved[event.id], preview.series)) {
          _moved.remove(event.id);
        }
        if (pending != null) _pending.remove(pending);
        notifyListeners();
      }
    }
  }

  /// Puts the last [reschedule], [move], or [delete] back: for a move, the
  /// series as it was and the created event deleted when there was one; for a
  /// delete, the event restored (#4828). Does nothing when there is nothing to
  /// put back. Throws what the save, delete, or restore threw.
  Future<void> undo() async {
    final step = _undo;
    if (step == null) return;
    _undo = null;
    switch (step) {
      case _UndoMove(:final series, :final createdId):
        if (createdId != null) _hidden.add(createdId);
        _moved[series.id] = series;
        _pending.clear();
        notifyListeners();
        try {
          await saveEvent(
            series.toDraft(),
            id: series.id,
            excludedStarts: series.excludedStarts,
          );
          if (createdId != null) await deleteEvent(createdId);
        } on Object {
          _hidden.remove(createdId);
          if (identical(_moved[series.id], series)) {
            _moved.remove(series.id);
          }
          _undo = step;
          rethrow;
        } finally {
          await refresh();
          _hidden.clear();
          if (identical(_moved[series.id], series)) {
            _moved.remove(series.id);
          }
          notifyListeners();
        }
      case _UndoDelete(:final eventId):
        try {
          await restoreEvent(eventId);
        } on Object {
          _undo = step;
          rethrow;
        } finally {
          await refresh();
        }
    }
  }

  /// What the views show for moving [event]'s [item] to [start] and [end].
  ({CalendarEvent series, CalendarEvent? created}) _preview(
    CalendarEvent event,
    CalendarEventItem item,
    DateTime start,
    DateTime end,
    CalendarMoveScope scope,
  ) {
    switch (scope) {
      case CalendarMoveScope.all:
        final draft = event.toDraft();
        final moved = draft.copyWith(
          start: _carried(draft.start, item.start, start),
          end: _carried(draft.end, item.end, end),
        );
        return (
          series: event
              .movedTo(moved.start, moved.end)
              .copyWith(
                repeatWeekdays: _shiftWeekdays(
                  event.repeatWeekdays,
                  item.start,
                  start,
                ),
                repeatMonthlyBy: _movedMonthlyBy(
                  event.repeatMonthlyBy,
                  moved.start,
                ),
                excludedStarts: _shift(event.excludedStarts, item.start, start),
              ),
          created: null,
        );
      case CalendarMoveScope.one:
        return (
          series: event.copyWith(
            excludedStarts: [...event.excludedStarts, item.start.toUtc()],
          ),
          created: _standalone(event, start, end),
        );
      case CalendarMoveScope.following:
        final day = DateTime(item.start.year, item.start.month, item.start.day);
        final prev = DateTime(day.year, day.month, day.day - 1);
        final at = item.start.toUtc();
        return (
          series: event.copyWith(
            repeatUntil: DateTime.utc(prev.year, prev.month, prev.day),
            excludedStarts: [
              for (final skipped in event.excludedStarts)
                if (skipped.toUtc().isBefore(at)) skipped,
            ],
          ),
          created: _standalone(event, start, end).copyWith(
            repeat: event.repeat,
            repeatInterval: event.repeatInterval,
            repeatWeekdays: _shiftWeekdays(
              event.repeatWeekdays,
              item.start,
              start,
            ),
            repeatMonthlyBy: _movedMonthlyBy(event.repeatMonthlyBy, start),
            repeatUntil: event.repeatUntil,
            clearRepeatUntil: event.repeatUntil == null,
            excludedStarts: _shift(
              [
                for (final skipped in event.excludedStarts)
                  if (skipped.toUtc().isAfter(at)) skipped,
              ],
              item.start,
              start,
            ),
          ),
        );
    }
  }

  /// [event]'s fields as a one-off running from [start] to [end].
  CalendarEvent _standalone(
    CalendarEvent event,
    DateTime start,
    DateTime end,
  ) => CalendarEvent(
    id: --_tempId,
    title: event.title,
    notes: event.notes,
    location: event.location,
    start: start.toUtc(),
    end: end.toUtc(),
    allDay: event.allDay,
    timeZone: event.timeZone,
    reminderMinutes: event.reminderMinutes,
    colorIndex: event.colorIndex,
    autoColor: event.autoColor,
    owner: event.owner,
    mine: event.mine,
    people: event.people,
    household: event.household,
    forMe: event.forMe,
    isPrivate: event.isPrivate,
  );

  /// [starts] carried as far as an occurrence went from [from] to [to].
  List<DateTime> _shift(List<DateTime> starts, DateTime from, DateTime to) {
    if (starts.isEmpty) return const [];
    return [
      for (final start in starts) _carried(start.toLocal(), from, to).toUtc(),
    ];
  }

  /// Whether [a] and [b] are the same minute on the local clock.
  bool _sameMinute(DateTime a, DateTime b) =>
      a.year == b.year &&
      a.month == b.month &&
      a.day == b.day &&
      a.hour == b.hour &&
      a.minute == b.minute;

  /// Rotates [weekdays] by the whole-day delta from [from] to [to].
  static List<int> _shiftWeekdays(
    List<int> weekdays,
    DateTime from,
    DateTime to,
  ) {
    if (weekdays.isEmpty) return const [];
    final dates = DateTime.utc(
      to.year,
      to.month,
      to.day,
    ).difference(DateTime.utc(from.year, from.month, from.day)).inDays;
    final shift = dates % 7;
    if (shift == 0) return weekdays;
    return CalendarEventDraft.canonicalWeekdays([
      for (final wd in weekdays) ((wd - 1 + shift) % 7 + 7) % 7 + 1,
    ]);
  }

  /// Keeps [CalendarMonthlyBy.lastWeekday] only while [movedStart] is still
  /// the last occurrence of its weekday in its month.
  static CalendarMonthlyBy _movedMonthlyBy(
    CalendarMonthlyBy by,
    DateTime movedStart,
  ) =>
      by == CalendarMonthlyBy.lastWeekday &&
          !CalendarDates.isLastWeekdayOfMonth(movedStart)
      ? CalendarMonthlyBy.weekday
      : by;

  /// [time] carried as far as an occurrence went [from] one time [to]
  /// another: as many dates on, at [to]'s time of day. Dates are counted in
  /// UTC, where no day is an hour short.
  static DateTime _carried(DateTime time, DateTime from, DateTime to) {
    final dates = _daysBetween(from, to);
    return DateTime(
      time.year,
      time.month,
      time.day + dates,
      to.hour,
      to.minute,
    );
  }

  /// Whole calendar days from [from]'s date to [to]'s, counted in UTC so a
  /// daylight saving day is still one day.
  static int _daysBetween(DateTime from, DateTime to) => DateTime.utc(
    to.year,
    to.month,
    to.day,
  ).difference(DateTime.utc(from.year, from.month, from.day)).inDays;

  bool _isFirstOccurrence(CalendarEvent event, CalendarEventItem occurrence) =>
      event.allDay
      ? CalendarDates.isSameDay(occurrence.start, event.localStart)
      : _sameMinute(occurrence.start, event.localStart);

  static DateTime _occurrenceInstant(DateTime start, {required bool allDay}) =>
      allDay ? DateTime.utc(start.year, start.month, start.day) : start.toUtc();

  /// Carries [draft]'s dates and times back onto [event]'s first occurrence
  /// when saving with [CalendarSeriesScope.all] from a later occurrence.
  static CalendarEventDraft _carriedDraftForSeries(
    CalendarEvent event,
    CalendarEventItem occurrence,
    CalendarEventDraft draft,
  ) {
    final startDeltaDays = _daysBetween(occurrence.start, draft.start);
    final first = event.localStart;
    final carriedStart = DateTime(
      first.year,
      first.month,
      first.day + startDeltaDays,
      draft.start.hour,
      draft.start.minute,
    );
    final spanDays = _daysBetween(draft.start, draft.end);
    final carriedEnd = DateTime(
      carriedStart.year,
      carriedStart.month,
      carriedStart.day + spanDays,
      draft.end.hour,
      draft.end.minute,
    );
    return draft.copyWith(start: carriedStart, end: carriedEnd);
  }

  /// Shifts [starts] by the move from [from] to [to] when [allDay] and
  /// [repeat] stay unchanged; drops them otherwise.
  List<DateTime> _carriedExclusions(
    CalendarEvent event,
    CalendarEventItem occurrence,
    CalendarEventDraft draft, {
    List<DateTime>? starts,
  }) {
    final source = starts ?? event.excludedStarts;
    if (source.isEmpty ||
        draft.repeat == CalendarRepeat.none ||
        draft.repeat != event.repeat ||
        draft.repeatInterval != event.repeatInterval ||
        draft.repeatMonthlyBy != event.repeatMonthlyBy ||
        !listEquals(
          CalendarEventDraft.canonicalWeekdays(draft.repeatWeekdays),
          CalendarEventDraft.canonicalWeekdays(event.repeatWeekdays),
        ) ||
        draft.allDay != event.allDay) {
      return const [];
    }
    if (event.allDay) {
      final delta = _daysBetween(occurrence.start, draft.start);
      return [
        for (final s in source) DateTime.utc(s.year, s.month, s.day + delta),
      ];
    }
    return _shift(source, occurrence.start, draft.start);
  }

  /// What the views show immediately while a scoped edit is in flight.
  ({CalendarEvent series, CalendarEvent? created}) _previewSave(
    CalendarEvent event,
    CalendarEventItem occurrence,
    CalendarEventDraft draft,
    CalendarEventDraft wireDraft,
    List<DateTime> wireExcluded,
    CalendarSeriesScope scope,
  ) {
    switch (scope) {
      case CalendarSeriesScope.all:
        return (
          series: _eventFromDraft(
            event,
            wireDraft,
            id: event.id,
            excludedStarts: wireExcluded,
          ),
          created: null,
        );
      case CalendarSeriesScope.one:
        return (
          series: event.copyWith(
            excludedStarts: [
              ...event.excludedStarts,
              _occurrenceInstant(occurrence.start, allDay: event.allDay),
            ],
          ),
          created: _eventFromDraft(
            event,
            draft
                .withRepeatPreset(CalendarRepeat.none)
                .copyWith(clearRepeatUntil: true),
            id: --_tempId,
            excludedStarts: const [],
          ),
        );
      case CalendarSeriesScope.following:
        final day = CalendarDates.dateOnly(occurrence.start);
        final prev = DateTime.utc(day.year, day.month, day.day - 1);
        final at = _occurrenceInstant(occurrence.start, allDay: event.allDay);
        final before = [
          for (final skipped in event.excludedStarts)
            if (skipped.toUtc().isBefore(at)) skipped,
        ];
        final after = [
          for (final skipped in event.excludedStarts)
            if (skipped.toUtc().isAfter(at)) skipped,
        ];
        var shiftedAfter = _carriedExclusions(
          event,
          occurrence,
          draft,
          starts: after,
        );
        final until = draft.savedRepeatUntil;
        if (until != null && shiftedAfter.isNotEmpty) {
          final untilDate = CalendarDates.dateOnly(until);
          shiftedAfter = [
            for (final s in shiftedAfter)
              if (!CalendarDates.dateOnly(
                draft.allDay ? DateTime(s.year, s.month, s.day) : s.toLocal(),
              ).isAfter(untilDate))
                s,
          ];
        }
        return (
          series: event.copyWith(repeatUntil: prev, excludedStarts: before),
          created: _eventFromDraft(
            event,
            draft,
            id: --_tempId,
            excludedStarts: shiftedAfter,
          ),
        );
    }
  }

  /// Builds an optimistic [CalendarEvent] from [draft] inheriting metadata
  /// from [base].
  CalendarEvent _eventFromDraft(
    CalendarEvent base,
    CalendarEventDraft draft, {
    required int id,
    required List<DateTime> excludedStarts,
  }) {
    final start = draft.allDay
        ? DateTime.utc(draft.start.year, draft.start.month, draft.start.day)
        : draft.start.toUtc();
    final end = draft.allDay
        ? DateTime.utc(draft.end.year, draft.end.month, draft.end.day)
        : draft.end.toUtc();
    final until = draft.savedRepeatUntil;
    final people = draft.household ? const <String>[] : draft.people;
    final autoColor = draft.colorIndex == null;
    final int? colorIndex;
    if (!autoColor) {
      colorIndex = draft.colorIndex;
    } else if (draft.household) {
      colorIndex = null;
    } else if (people.length == 1) {
      colorIndex = personColors[people.first];
    } else if (people.isEmpty) {
      colorIndex = personColors[base.owner];
    } else {
      colorIndex = null;
    }
    final me = currentUsername();
    final forMe =
        draft.household ||
        (people.isEmpty ? base.mine : (me != null && people.contains(me)));
    return CalendarEvent(
      id: id,
      calendarId: base.calendarId,
      title: draft.savedTitle,
      notes: draft.notes,
      location: draft.location.trim(),
      start: start,
      end: end,
      allDay: draft.allDay,
      timeZone: base.timeZone,
      repeat: draft.repeat,
      repeatInterval: draft.repeatInterval,
      repeatWeekdays: draft.repeatWeekdays,
      repeatMonthlyBy: draft.repeatMonthlyBy,
      repeatUntil: until == null
          ? null
          : DateTime.utc(until.year, until.month, until.day),
      excludedStarts: excludedStarts,
      reminderMinutes: draft.reminderMinutes,
      colorIndex: colorIndex,
      autoColor: autoColor,
      owner: base.owner,
      mine: base.mine,
      people: people,
      household: draft.household,
      forMe: forMe,
      kind: draft.repeat == CalendarRepeat.yearly && draft.allDay
          ? draft.kind
          : CalendarEventKind.event,
      isPrivate: draft.isPrivate,
    );
  }

  /// Deletes event [id] and reloads. Records it as the step [undo] restores
  /// (#4828). Throws what the delete threw.
  Future<void> delete(int id) async {
    await deleteEvent(id);
    _undo = _UndoDelete(id);
    await refresh();
  }

  /// Reloads after event [id] is restored from Recently deleted (#4828) and
  /// clears a matching pending delete undo so Ctrl+Z does not retry it.
  Future<void> onEventRestored(int id) async {
    if (_undo case _UndoDelete(:final eventId) when eventId == id) {
      _undo = null;
    }
    await refresh();
  }

  /// The calendar as an .ics file, for a one-time import elsewhere.
  Future<Uint8List> downloadICal() => downloadICalFile();

  /// Imports the .ics file [bytes] and reloads. Throws what the import threw.
  Future<ICalImportResult> importICal(Uint8List bytes) async {
    final result = await importICalFile(bytes);
    await refresh();
    return result;
  }

  /// Answers an event from `/api/v1/events`: another client changed the
  /// calendar, so reload.
  void onServerEvent(String kind) {
    if (kind == 'calendar_changed') unawaited(refresh());
  }

  /// Hides [item]'s reminder bar until the app restarts.
  void dismissReminder(CalendarEventItem item) {
    _dismissed.add(item.key);
    notifyListeners();
  }

  /// Starts advancing [now] every minute, so the now line and due reminders
  /// keep up with the clock.
  void startClock() {
    _ticker ??= Timer.periodic(const Duration(minutes: 1), (_) {
      _now = clock();
      notifyListeners();
    });
  }

  // A load that finishes after the page has gone must not notify it.

  @override
  void dispose() {
    _ticker?.cancel();
    followed
      ..removeListener(notifyListeners)
      ..dispose();
    holidays
      ..removeListener(notifyListeners)
      ..dispose();
    newEventReminders.dispose();
    super.dispose();
  }
}

/// Events loaded from [from] onward, a chunk at a time, up to [until].
class _Lookahead {
  _Lookahead(this.from, this.until) : end = from;

  /// The first date looked at.
  final DateTime from;

  /// The date it stops before.
  final DateTime until;

  /// The date loading has reached: events before it are all in [events].
  DateTime end;

  /// How many days the next chunk covers.
  int chunkDays = CalendarController._firstChunkDays;

  /// The stored events loaded so far, by id.
  final Map<int, CalendarEvent> events = {};

  /// The chunk on its way, or null.
  Future<List<CalendarEvent>>? busy;

  /// Whether everything up to [until] is loaded.
  bool get complete => !end.isBefore(until);
}

/// One undoable calendar action: either a move or a delete (#4828).
sealed class _UndoStep {
  const _UndoStep();
}

/// The last completed move, so one undo can put the series back and delete
/// the event the move created.
class _UndoMove extends _UndoStep {
  const _UndoMove(this.series, this.createdId);

  /// The series as it was before the move.
  final CalendarEvent series;

  /// The one-off or new series the move created, or null.
  final int? createdId;
}

/// The last completed delete, so one undo can restore the event.
class _UndoDelete extends _UndoStep {
  const _UndoDelete(this.eventId);

  /// The soft-deleted event's server id.
  final int eventId;
}
