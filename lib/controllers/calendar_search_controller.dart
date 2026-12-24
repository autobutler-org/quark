import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/models/calendar_holiday.dart';
import 'package:quark/models/calendar_search_result.dart';
import 'package:quark/services/calendar_service.dart';
import 'package:quark/utils/calendar_search_config.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Injectable event-only search call matching [CalendarService.searchEvents].
typedef SearchCalendarEventsFn =
    Future<List<CalendarSearchResult>> Function(String query);

/// Injectable full search call matching [CalendarService.searchCalendar].
typedef SearchCalendarFn =
    Future<CalendarSearchResponse> Function(String query);

/// State behind Calendar search (#4825): debounced queries, in-flight loading
/// and error tracking, and grouping results into "Coming up" (soonest first)
/// and "Earlier" (most recent first).
///
/// Queries shorter than [CalendarSearchConfig.minQueryLength] after trimming
/// clear previous results without hitting the network. A monotonically
/// increasing generation counter drops out-of-order responses.
class CalendarSearchController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller backed by [searchCalendar] (defaults to
  /// [CalendarService.searchCalendar], or wraps [searchEvents] when provided
  /// by tests), [debounce], and [clock].
  CalendarSearchController({
    SearchCalendarFn? searchCalendar,
    SearchCalendarEventsFn? searchEvents,
    Duration debounce = CalendarSearchConfig.searchDebounce,
    DateTime Function()? clock,
  }) : _searchCalendar =
           searchCalendar ??
           (searchEvents != null
               ? (q) async =>
                     CalendarSearchResponse(results: await searchEvents(q))
               : CalendarService.searchCalendar),
       _debounce = debounce,
       _clock = clock ?? DateTime.now;

  final SearchCalendarFn _searchCalendar;
  final Duration _debounce;
  final DateTime Function() _clock;

  Timer? _timer;
  int _generation = 0;

  String _query = '';
  bool _isLoading = false;
  bool _hasSearched = false;
  Object? _error;
  List<CalendarSearchResult> _rawResults = const [];
  List<CalendarEventItem> _comingUp = const [];
  List<CalendarEventItem> _earlier = const [];
  List<CalendarHolidaySearchItem> _holidays = const [];

  /// The raw query text currently held by the controller.
  String get query => _query;

  /// Whether a search request is currently running.
  bool get isLoading => _isLoading;

  /// Whether a search has completed for the current query.
  bool get hasSearched => _hasSearched;

  /// The last failed search error, or null.
  Object? get error => _error;

  /// Matching occurrences at or after now, ordered soonest first.
  List<CalendarEventItem> get comingUp => _comingUp;

  /// Matching occurrences before now, ordered most recent first.
  List<CalendarEventItem> get earlier => _earlier;

  /// Matching public holidays, shown under **Holidays** (#4887).
  List<CalendarHolidaySearchItem> get holidays => _holidays;

  /// Updates the query from typing and schedules a debounced search when the
  /// trimmed text meets [CalendarSearchConfig.minQueryLength].
  void setQuery(String value, {bool showPeople = true}) {
    _query = value;
    _timer?.cancel();
    _timer = null;

    final trimmed = value.trim();
    if (trimmed.length < CalendarSearchConfig.minQueryLength) {
      _generation++;
      _isLoading = false;
      _hasSearched = false;
      _error = null;
      _rawResults = const [];
      _comingUp = const [];
      _earlier = const [];
      _holidays = const [];
      notifyListeners();
      return;
    }

    _error = null;
    if (_debounce == Duration.zero) {
      unawaited(_runSearch(trimmed, showPeople: showPeople));
      return;
    }
    _timer = Timer(_debounce, () {
      _timer = null;
      unawaited(_runSearch(trimmed, showPeople: showPeople));
    });
    notifyListeners();
  }

  /// Runs a search immediately without waiting for the debounce timer, such as
  /// when restoring a query from the URL on page load. Pass [notify] false
  /// when called during `didChangeDependencies` or `didUpdateWidget` so the
  /// synchronous state update does not trigger a rebuild mid-build.
  Future<void> searchNow(
    String value, {
    bool showPeople = true,
    bool notify = true,
  }) async {
    _query = value;
    _timer?.cancel();
    _timer = null;

    final trimmed = value.trim();
    if (trimmed.length < CalendarSearchConfig.minQueryLength) {
      _generation++;
      _isLoading = false;
      _hasSearched = false;
      _error = null;
      _rawResults = const [];
      _comingUp = const [];
      _earlier = const [];
      _holidays = const [];
      if (notify) notifyListeners();
      return;
    }
    await _runSearch(trimmed, showPeople: showPeople, notifyStart: notify);
  }

  /// Retries the current query immediately after an error.
  Future<void> retry({bool showPeople = true}) =>
      searchNow(_query, showPeople: showPeople);

  /// Updates whether rows display people avatars when the household state loads.
  void setShowPeople(bool showPeople) {
    if (_rawResults.isEmpty) return;
    _regroup(showPeople: showPeople);
    notifyListeners();
  }

  /// Cancels any pending search and clears all search state.
  void clear({bool notify = true}) {
    _timer?.cancel();
    _timer = null;
    _generation++;
    _query = '';
    _isLoading = false;
    _hasSearched = false;
    _error = null;
    _rawResults = const [];
    _comingUp = const [];
    _earlier = const [];
    _holidays = const [];
    if (notify) notifyListeners();
  }

  Future<void> _runSearch(
    String trimmed, {
    required bool showPeople,
    bool notifyStart = true,
  }) async {
    final gen = ++_generation;
    _isLoading = true;
    _error = null;
    if (notifyStart) notifyListeners();

    try {
      final response = await _searchCalendar(trimmed);
      if (isDisposed || gen != _generation) return;
      _rawResults = response.results;
      _holidays = [for (final h in response.holidays) h.toItem()];
      _regroup(showPeople: showPeople);
      _isLoading = false;
      _hasSearched = true;
      _error = null;
      notifyListeners();
    } catch (e) {
      if (isDisposed || gen != _generation) return;
      _isLoading = false;
      _hasSearched = true;
      _error = e;
      _rawResults = const [];
      _comingUp = const [];
      _earlier = const [];
      _holidays = const [];
      notifyListeners();
    }
  }

  void _regroup({required bool showPeople}) {
    final now = _clock();
    final today = CalendarDates.dateOnly(now);
    final comingUp = <CalendarEventItem>[];
    final earlier = <CalendarEventItem>[];

    for (final result in _rawResults) {
      final event = result.event;
      if (event.repeat == CalendarRepeat.none) {
        final item = _toItem(
          event,
          event.localStart,
          event.localEnd,
          showPeople: showPeople,
        );
        final isUpcoming = event.allDay
            ? !CalendarDates.dateOnly(event.localStart).isBefore(today)
            : !event.localStart.isBefore(now);
        if (isUpcoming) {
          comingUp.add(item);
        } else {
          earlier.add(item);
        }
        continue;
      }

      final nextStart = result.localNextOccurrence;
      if (nextStart != null) {
        comingUp.add(
          _toItem(
            event,
            nextStart,
            _occurrenceEnd(event, nextStart),
            showPeople: showPeople,
          ),
        );
      }
      final prevStart = result.localPreviousOccurrence;
      if (prevStart != null) {
        earlier.add(
          _toItem(
            event,
            prevStart,
            _occurrenceEnd(event, prevStart),
            showPeople: showPeople,
          ),
        );
      }
    }

    comingUp.sort((a, b) {
      final cmp = a.start.compareTo(b.start);
      return cmp != 0 ? cmp : a.eventId.compareTo(b.eventId);
    });
    earlier.sort((a, b) {
      final cmp = b.start.compareTo(a.start);
      return cmp != 0 ? cmp : a.eventId.compareTo(b.eventId);
    });

    _comingUp = comingUp;
    _earlier = earlier;
  }

  static DateTime _occurrenceEnd(CalendarEvent event, DateTime start) {
    if (event.allDay) {
      final spanDays =
          DateTime.utc(event.end.year, event.end.month, event.end.day)
              .difference(
                DateTime.utc(
                  event.start.year,
                  event.start.month,
                  event.start.day,
                ),
              )
              .inDays;
      return CalendarDates.addDays(start, spanDays < 1 ? 1 : spanDays);
    }
    return start.add(event.end.difference(event.start));
  }

  static CalendarEventItem _toItem(
    CalendarEvent event,
    DateTime start,
    DateTime end, {
    required bool showPeople,
  }) => CalendarEventItem(
    eventId: event.id,
    title: event.title,
    start: start,
    end: end,
    allDay: event.allDay,
    colorIndex: event.colorIndex,
    location: event.location,
    repeat: event.repeat,
    repeatUntil: event.localRepeatUntil,
    reminderMinutes: event.readOnly ? null : event.reminderMinutes,
    readOnly: event.readOnly,
    people: showPeople ? event.whose : const [],
    household: event.household,
  );

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
