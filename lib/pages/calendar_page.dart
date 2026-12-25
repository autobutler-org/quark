import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/controllers/calendar_controller.dart';
import 'package:quark/controllers/calendar_search_controller.dart';
import 'package:quark/controllers/phone_calendar_sync_controller.dart';
import 'package:quark/models/calendar_view.dart';
import 'package:quark/router.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/widgets/calendar/calendar_bar_bottom.dart';
import 'package:quark/widgets/calendar/calendar_body.dart';
import 'package:quark/widgets/calendar/calendar_search_bar.dart';
import 'package:quark/widgets/calendar/show_calendar_deleted_events.dart';
import 'package:quark/widgets/calendar/show_calendar_event_details.dart';
import 'package:quark/widgets/calendar/show_calendar_event_editor.dart';
import 'package:quark/widgets/calendar/show_calendar_followed_event.dart';
import 'package:quark/widgets/calendar/show_calendar_holiday_view.dart';
import 'package:quark/widgets/calendar/show_calendar_print_dialog.dart';
import 'package:quark/widgets/calendar/show_calendar_sync_dialog.dart';
import 'package:quark/widgets/layout/app_drawer.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The household calendar (#1144): List, Day, Week, Month and Upcoming views
/// of one shared calendar, and the form that creates and edits its events.
///
/// The view is the route's (`/calendar/<view>`) and the date its `date` query,
/// so every step, switch and Today is a `context.go` and the address bar
/// always says what is on screen. [CalendarController] holds everything else.
///
/// On a phone (#4231) New event is a + button, Sync and Print (#4867) sit
/// under More, and whose events to show moves from its own row into the view
/// menu. Month there lists the selected date's events under the grid (#4862),
/// and that date is the route's `date`.
class CalendarPage extends StatefulWidget {
  const CalendarPage({
    required this.view,
    required this.onViewSelected,
    this.clock = DateTime.now,
    super.key,
  });

  /// The view the route names.
  final CalendarView view;

  /// Switches the view, keeping the date; from `tabbedRoutes`.
  final ValueChanged<CalendarView> onViewSelected;

  /// Reads the current time, which says what day today is; a test passes a
  /// fixed one.
  final DateTime Function() clock;

  @override
  State<CalendarPage> createState() => _CalendarPageState();
}

class _CalendarPageState extends State<CalendarPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final CalendarController _calendar = CalendarController(
    clock: widget.clock,
  )..startClock();
  late final CalendarSearchController _search = CalendarSearchController(
    clock: widget.clock,
  );
  final TextEditingController _searchText = TextEditingController();
  bool _searchOpen = false;
  bool _lastHasHousehold = false;
  int _lastPhoneSyncRevision =
      PhoneCalendarSyncController.instance.remoteMutationRevision;
  StreamSubscription<FileEvent>? _events;

  @override
  void initState() {
    super.initState();
    _calendar.addListener(_onCalendarChanged);
    PhoneCalendarSyncController.instance.addListener(_onPhoneSyncChanged);
    _events = EventsService.instance.events.listen(
      (event) => _calendar.onServerEvent(event.kind),
    );
  }

  void _onPhoneSyncChanged() {
    final rev = PhoneCalendarSyncController.instance.remoteMutationRevision;
    if (rev == _lastPhoneSyncRevision) return;
    _lastPhoneSyncRevision = rev;
    unawaited(_calendar.refresh());
  }

  void _onCalendarChanged() {
    if (_calendar.hasHousehold == _lastHasHousehold) return;
    _lastHasHousehold = _calendar.hasHousehold;
    _search.setShowPeople(_lastHasHousehold);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _followRoute();
  }

  @override
  void didUpdateWidget(CalendarPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _followRoute();
  }

  @override
  void dispose() {
    PhoneCalendarSyncController.instance.removeListener(_onPhoneSyncChanged);
    _calendar.removeListener(_onCalendarChanged);
    _events?.cancel();
    _searchText.dispose();
    _search.dispose();
    _calendar.dispose();
    super.dispose();
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    super.didChangeLocales(locales);
    _followRoute();
  }

  /// Shows the view, date and filter the route names; a missing or bad date
  /// is today, and no filter is everyone's events. Weeks start where the
  /// device's locale starts them (#2539).
  void _followRoute() {
    final query = GoRouterState.of(context).uri.queryParameters;
    final date =
        DateTime.tryParse(query[AppRoutes.calendarDateParam] ?? '') ??
        _calendar.today;
    final person = query[AppRoutes.calendarPersonParam];
    unawaited(
      _calendar.show(
        widget.view,
        date,
        mineOnly: query[AppRoutes.calendarMineParam] == 'true',
        person: person == null || person.isEmpty ? null : person,
        firstWeekday: firstWeekdayForLocale(
          View.of(context).platformDispatcher.locale,
        ),
      ),
    );
    final searchQuery = query[AppRoutes.calendarSearchParam] ?? '';
    if (searchQuery != _search.query) {
      if (searchQuery.isNotEmpty) {
        _searchOpen = true;
        _searchText.value = TextEditingValue(
          text: searchQuery,
          selection: TextSelection.collapsed(offset: searchQuery.length),
        );
        unawaited(
          _search.searchNow(
            searchQuery,
            showPeople: _calendar.hasHousehold,
            notify: false,
          ),
        );
      } else {
        _searchText.clear();
        _search.clear(notify: false);
      }
    }
  }

  @override
  Future<void> refresh() => _calendar.refresh();

  /// Goes to [view] around [date], keeping the filter unless [mine] or
  /// [person] replaces it.
  ///
  /// The page shows it at once and the URL follows, so the arrows are not a
  /// beat behind the click (#2888). When the route lands, [_followRoute]
  /// finds it already on show.
  void _go(
    CalendarView view,
    DateTime date, {
    bool? mine,
    String? person,
    bool everyone = false,
  }) {
    final mineOnly = everyone ? false : (mine ?? _calendar.mineOnly);
    final who = everyone || mine == true ? null : (person ?? _calendar.person);
    unawaited(_calendar.show(view, date, mineOnly: mineOnly, person: who));
    context.go(
      AppRoutes.calendarView(view, date: date, mine: mineOnly, person: who),
    );
  }

  /// Asks for a date with the platform picker, starting on the one on show,
  /// and goes there in [view]. Cancel leaves the calendar where it was.
  Future<void> _pickDate(CalendarView view) async {
    final anchor = _calendar.anchor;
    final picked = await showDatePicker(
      context: context,
      initialDate: anchor,
      firstDate: DateTime(anchor.year - 50),
      lastDate: DateTime(anchor.year + 50),
    );
    if (picked == null || !mounted) return;
    _go(view, picked);
  }

  /// Opens [item] to read first (#4823): the read-only view for an event of a
  /// followed calendar (#4885), or `CalendarEventDetails` for a household
  /// event, where Edit opens the form on the event and Copy opens it as a new
  /// event with the same fields on the same date.
  Future<void> _open(CalendarEventItem item) async {
    final event = _calendar.eventById(item.eventId);
    if (event == null) return;
    if (event.readOnly) {
      final copy = await showCalendarFollowedEvent(
        context,
        item: item,
        calendarName:
            _calendar.followed.byId(event.calendarId)?.name ??
            'a calendar you follow',
        notes: event.notes,
      );
      if (copy && mounted) {
        await showCalendarEventEditor(
          context,
          calendar: _calendar,
          draft: event.toDraft(),
        );
      }
      return;
    }
    final action = await showCalendarEventDetails(
      context,
      calendar: _calendar,
      event: event,
      occurrence: item,
    );
    if (!mounted || action == null) return;
    var deleted = action == CalendarEventDetailsAction.deleted;
    switch (action) {
      case CalendarEventDetailsAction.edit:
        deleted = await showCalendarEventEditor(
          context,
          calendar: _calendar,
          draft: event.toDraft(occurrence: item),
          eventId: event.id,
          isOwner: event.mine,
          hasOwner: event.owner.isNotEmpty,
          occurrence: item,
        );
      case CalendarEventDetailsAction.copy:
        await showCalendarEventEditor(
          context,
          calendar: _calendar,
          draft: event.toDraft().copyWith(start: item.start, end: item.end),
        );
      case CalendarEventDetailsAction.deleted:
        break;
    }
    if (deleted && mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: const Text('Deleted'),
            action: SnackBarAction(
              key: const ValueKey('calendar_delete_undo'),
              label: 'Undo',
              onPressed: _undoKey,
            ),
          ),
        );
    }
  }

  /// Moves [item] to [start] and [end], a drag or a key press on the
  /// timeline. A repeating event asks which occurrences move. The move then
  /// says where it went, with an Undo that Ctrl+Z does too (#3184, #3215).
  Future<void> _reschedule(
    CalendarEventItem item,
    DateTime start,
    DateTime end,
  ) async {
    // A followed calendar's events and events with unknown repeats are not
    // moved on the timeline.
    if (item.readOnly || item.repeat == CalendarRepeat.unknown) return;
    if (item.repeat != CalendarRepeat.none) {
      final scope = await showDialog<CalendarSeriesScope>(
        context: context,
        builder: (ctx) => CalendarSeriesScopeDialog(
          title: item.title,
          action: CalendarSeriesAction.move,
          onThisEvent: () => Navigator.of(ctx).pop(CalendarSeriesScope.one),
          onThisAndFollowing: () =>
              Navigator.of(ctx).pop(CalendarSeriesScope.following),
          onAllEvents: () => Navigator.of(ctx).pop(CalendarSeriesScope.all),
          onCancel: () => Navigator.of(ctx).pop(),
        ),
      );
      if (scope == null || !mounted) return;
      if (!await _move(() => _calendar.move(item, start, end, scope)) ||
          !mounted) {
        return;
      }
    } else if (!await _move(() => _calendar.reschedule(item, start, end)) ||
        !mounted) {
      return;
    }
    final use24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            start == item.start
                ? 'Now ends at ${CalendarLabels.time(end, use24Hour: use24Hour)}'
                : 'Moved to ${CalendarLabels.weekdayShort(start.weekday)} '
                      '${CalendarLabels.time(start, use24Hour: use24Hour)}',
          ),
          action: SnackBarAction(
            key: const ValueKey('calendar_move_undo'),
            label: 'Undo',
            onPressed: _undoKey,
          ),
        ),
      );
  }

  /// Runs [action], and says so when the Quark would not save it. Returns
  /// whether it saved.
  Future<bool> _move(Future<void> Function() action) async {
    try {
      await action();
      return true;
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, 'move the event'));
      }
      return false;
    }
  }

  /// Puts the last move or delete back. Ctrl+Z and the snackbar's Undo both
  /// call it.
  void _undoKey() => unawaited(_undo());

  Future<void> _undo() async {
    if (!mounted) return;
    final action = _calendar.isDeleteUndo ? 'undo the delete' : 'undo the move';
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    try {
      await _calendar.undo();
    } catch (e) {
      if (mounted) {
        showMessage(context, Errors.message(e, action));
      }
    }
  }

  void _toggleSearch() {
    if (_searchOpen) {
      _closeSearch();
    } else {
      setState(() => _searchOpen = true);
    }
  }

  void _onSearchChanged(String value) {
    _search.setQuery(value, showPeople: _calendar.hasHousehold);
    context.go(
      AppRoutes.calendarView(
        _calendar.view,
        date: _calendar.anchor,
        mine: _calendar.mineOnly,
        person: _calendar.person,
        query: value,
      ),
    );
  }

  void _closeSearch({bool updateUrl = true}) {
    setState(() => _searchOpen = false);
    _searchText.clear();
    _search.clear();
    if (updateUrl) {
      context.go(
        AppRoutes.calendarView(
          _calendar.view,
          date: _calendar.anchor,
          mine: _calendar.mineOnly,
          person: _calendar.person,
        ),
      );
    }
  }

  void _openSearchResult(CalendarEventItem item) {
    _closeSearch(updateUrl: false);
    _go(CalendarView.day, CalendarDates.dateOnly(item.start));
  }

  void _openHolidaySearchResult(CalendarHolidaySearchItem item) {
    final target = item.primaryDate;
    if (target == null) return;
    _closeSearch(updateUrl: false);
    _go(CalendarView.day, CalendarDates.dateOnly(target));
  }

  Future<void> _openHoliday(CalendarHolidayItem holiday) async {
    final addEvent = await showCalendarHolidayView(context, holiday: holiday);
    if (addEvent && mounted) {
      await _create(_calendar.newAllDayEventOn(holiday.date));
    }
  }

  Future<void> _setShowHolidays(bool visible) async {
    try {
      await _calendar.holidays.setShowHolidays(visible);
    } catch (e) {
      if (mounted) {
        showMessage(
          context,
          Errors.message(e, visible ? 'show holidays' : 'hide holidays'),
        );
      }
    }
  }

  Future<void> _create(CalendarEventDraft draft) =>
      showCalendarEventEditor(context, calendar: _calendar, draft: draft);

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): _undoKey,
        const SingleActivator(LogicalKeyboardKey.keyZ, meta: true): _undoKey,
      },
      child: Focus(
        autofocus: true,
        child: ListenableBuilder(
          listenable: Listenable.merge([_calendar, _search]),
          builder: (context, _) {
            final view = _calendar.view;
            final error = _calendar.error;
            final searchError = _search.error;
            final phone = QuarkAppBar.isCompact(context);
            void onEveryone() => _go(view, _calendar.anchor, everyone: true);
            void onMine() => _go(view, _calendar.anchor, mine: true);
            void onPerson(String name) =>
                _go(view, _calendar.anchor, mine: false, person: name);
            void onPrint() =>
                showCalendarPrintDialog(context, calendar: _calendar);
            void onSync() =>
                showCalendarSyncDialog(context, calendar: _calendar);
            void onRecentlyDeleted() =>
                showCalendarDeletedEvents(context, calendar: _calendar);
            final searchButton = QuarkBarIconButton(
              key: const ValueKey('calendar_search'),
              icon: QuarkIcons.search,
              tooltip: 'Search',
              selected: _searchOpen,
              onPressed: _toggleSearch,
            );
            return QuarkPageScaffold(
              title: 'Calendar',
              icon: QuarkIcons.calendar_month_outlined,
              drawer: const AppDrawer(
                activeSection: QuarkDrawerSection.calendar,
              ),
              body: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_searchOpen)
                    CalendarSearchBar(
                      controller: _searchText,
                      onChanged: _onSearchChanged,
                      onClose: _closeSearch,
                    )
                  // With one account there is nobody to choose between.
                  else if (!phone && _calendar.hasHousehold)
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: CalendarPersonFilter(
                        mine: _calendar.mineOnly,
                        person: _calendar.person,
                        people: _calendar.people,
                        colors: _calendar.personColors,
                        myColor: _calendar.myColor,
                        onEveryone: onEveryone,
                        onMine: onMine,
                        onPerson: onPerson,
                      ),
                    ),
                  Expanded(
                    child: _searchOpen
                        ? CalendarSearchResults(
                            comingUp: _search.comingUp,
                            earlier: _search.earlier,
                            holidays: _search.holidays,
                            hasSearched: _search.hasSearched,
                            isLoading: _search.isLoading,
                            error: searchError == null
                                ? null
                                : Errors.message(
                                    searchError,
                                    'search the calendar',
                                  ),
                            onEventTap: _openSearchResult,
                            onHolidayTap: _openHolidaySearchResult,
                            onRetry: () => _search.retry(
                              showPeople: _calendar.hasHousehold,
                            ),
                          )
                        : CalendarBody(
                            view: view,
                            anchor: _calendar.anchor,
                            days: _calendar.days,
                            today: _calendar.today,
                            now: _calendar.now,
                            occurrences: _calendar.occurrences,
                            upcoming: _calendar.upcoming,
                            agenda: _calendar.agenda,
                            holidays: _calendar.viewHolidays,
                            upcomingHolidays: _calendar.upcomingHolidays,
                            canToggleHolidays:
                                _calendar.holidays.isAvailable &&
                                _calendar.holidays.enabled,
                            showHolidays: _calendar.holidays.showHolidays,
                            onShowHolidaysChanged: (on) =>
                                unawaited(_setShowHolidays(on)),
                            isInitialLoad: _calendar.isInitialLoad,
                            isLoading: _calendar.isLoading,
                            firstWeekday: _calendar.firstWeekday,
                            dueReminder: _calendar.dueReminder,
                            error: error == null
                                ? null
                                : Errors.message(error, 'load your calendar'),
                            onPrevious: () =>
                                _go(view, _calendar.previousAnchor),
                            onNext: () => _go(view, _calendar.nextAnchor),
                            onRetry: manualRefresh,
                            onRefresh: manualRefresh,
                            onDayTap: (day) => _go(CalendarView.day, day),
                            onDaySelected: (day) =>
                                _go(CalendarView.month, day),
                            onCreateOn: (day) =>
                                _create(_calendar.newAllDayEventOn(day)),
                            onCreateAt: (start) =>
                                _create(_calendar.newEventAt(start)),
                            onEventTap: _open,
                            onHolidayTap: _openHoliday,
                            onEventReschedule: _reschedule,
                            onAddEvent: () => _create(_calendar.newEvent()),
                            onDismissReminder: _calendar.dismissReminder,
                            nextEvent: _calendar.nextAfterWeek,
                            onNextEventTap: (item) =>
                                _go(CalendarView.list, item.start),
                            hasMoreUpcoming: _calendar.hasMoreUpcoming,
                            isLoadingMoreUpcoming:
                                _calendar.isLoadingMoreUpcoming,
                            onShowMore: _calendar.showMoreUpcoming,
                          ),
                  ),
                ],
              ),
              appBar: QuarkAppBar(
                label: 'Calendar',
                icon: QuarkIcons.calendar_month_outlined,
                onRefresh: manualRefresh,
                isRefreshing: isRefreshing,
                actions: [
                  searchButton,
                  if (!phone) ...[
                    QuarkBarChip(
                      key: const ValueKey('calendar_new_event'),
                      icon: QuarkIcons.add,
                      label: 'New event',
                      onPressed: () => _create(_calendar.newEvent()),
                    ),
                    QuarkBarChip(
                      key: const ValueKey('calendar_sync'),
                      icon: QuarkIcons.cloud_sync_outlined,
                      label: 'Sync',
                      onPressed: onSync,
                    ),
                    QuarkBarIconButton(
                      key: const ValueKey('calendar_print'),
                      icon: QuarkIcons.print_outlined,
                      tooltip: 'Print',
                      onPressed: onPrint,
                    ),
                  ],
                  QuarkBarMenuButton(
                    buttonKey: const ValueKey('calendar_more'),
                    icon: QuarkIcons.more_horiz_rounded,
                    label: 'More',
                    tooltip: 'More',
                    menuChildren: [
                      if (phone) ...[
                        MenuItemButton(
                          key: const ValueKey('calendar_sync'),
                          onPressed: onSync,
                          child: quarkMenuLabel(
                            leading: const Icon(QuarkIcons.cloud_sync_outlined),
                            label: const Text('Sync'),
                          ),
                        ),
                        MenuItemButton(
                          key: const ValueKey('calendar_print'),
                          onPressed: onPrint,
                          child: quarkMenuLabel(
                            leading: const Icon(QuarkIcons.print_outlined),
                            label: const Text('Print'),
                          ),
                        ),
                      ],
                      MenuItemButton(
                        key: const ValueKey('calendar_recently_deleted'),
                        onPressed: onRecentlyDeleted,
                        child: quarkMenuLabel(
                          leading: const Icon(QuarkIcons.delete_outline),
                          label: const Text('Recently deleted'),
                        ),
                      ),
                    ],
                  ),
                ],
                bottom: _searchOpen
                    ? null
                    : CalendarBarBottom(
                        view: view,
                        anchor: _calendar.anchor,
                        days: _calendar.days,
                        onPrevious: () => _go(view, _calendar.previousAnchor),
                        onNext: () => _go(view, _calendar.nextAnchor),
                        onToday: () => _go(view, _calendar.today),
                        onViewSelected: widget.onViewSelected,
                        onTitleTap: () => _pickDate(view),
                        mine: _calendar.mineOnly,
                        person: _calendar.person,
                        people: _calendar.people,
                        colors: _calendar.personColors,
                        myColor: _calendar.myColor,
                        onEveryone: _calendar.hasHousehold ? onEveryone : null,
                        onMine: _calendar.hasHousehold ? onMine : null,
                        onPerson: onPerson,
                      ),
              ),
              // The same key as the wide bar's chip: one action, one key.
              floatingActionButton: phone && !_searchOpen
                  ? QuarkCreateFab(
                      key: const ValueKey('calendar_new_event'),
                      tooltip: 'New event',
                      visible: true,
                      onPressed: () => _create(_calendar.newEvent()),
                    )
                  : null,
            );
          },
        ),
      ),
    );
  }
}
