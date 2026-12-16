import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/models/followed_calendar.dart';
import 'package:quark/services/calendar_service.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

typedef ListFollowedCalendarsFn = Future<List<FollowedCalendar>> Function();
typedef FollowCalendarFn =
    Future<FollowedCalendar> Function(
      String link,
      String name, {
      int colorIndex,
    });
typedef UpdateFollowedCalendarFn =
    Future<FollowedCalendar> Function(int id, {String? name, int? colorIndex});
typedef UnfollowCalendarFn = Future<void> Function(int id);
typedef LoadMySettingsFn = Future<Map<String, dynamic>> Function();
typedef UpdateMySettingsFn =
    Future<Map<String, dynamic>> Function(
      Map<String, dynamic> Function(Map<String, dynamic> current) change,
    );

/// The calendars the household follows from a link (#4885), and which of
/// them the signed-in account hides.
///
/// The list comes from the Quark; the hidden ones are `hiddenCalendars` in
/// the account's own settings, so hiding one hides it on every device the
/// account signs in on. Showing or hiding changes what is on screen at once
/// and saves behind it; a save that fails puts it back and throws.
///
/// Following, recoloring and stopping change events, so each calls
/// [onEventsChanged], which the calendar sets to reload what it shows.
class FollowedCalendarsController extends ChangeNotifier with SafeNotifier {
  FollowedCalendarsController({
    this.listFollowed = CalendarService.listFollowed,
    this.followCalendar = CalendarService.follow,
    this.updateFollowed = CalendarService.updateFollowed,
    this.unfollowCalendar = CalendarService.unfollow,
    this.loadMySettings = SettingsService.getMySettings,
    this.updateMySettings = SettingsService.updateMySettings,
  });

  final ListFollowedCalendarsFn listFollowed;
  final FollowCalendarFn followCalendar;
  final UpdateFollowedCalendarFn updateFollowed;
  final UnfollowCalendarFn unfollowCalendar;
  final LoadMySettingsFn loadMySettings;
  final UpdateMySettingsFn updateMySettings;

  /// Reloads the calendar's events after a change to a followed calendar
  /// changed them. Set by the calendar that owns this.
  Future<void> Function()? onEventsChanged;

  static const String _hiddenKey = 'hiddenCalendars';

  List<FollowedCalendar> _calendars = const [];
  Set<int> _hidden = const {};
  bool _isLoading = false;
  bool _isAvailable = true;
  Object? _error;
  bool _isFollowing = false;
  Object? _followError;

  /// The followed calendars, as the Quark lists them.
  List<FollowedCalendar> get calendars => _calendars;

  /// Whether the list is loading.
  bool get isLoading => _isLoading;

  /// Whether the Quark can follow calendars at all. One from before #4882
  /// answers the list with a 404, and the Sync dialog then leaves following
  /// out.
  bool get isAvailable => _isAvailable;

  /// Why the list could not load, or null. The page words it with `Errors`.
  Object? get error => _error;

  /// Whether the Quark is checking a link to follow.
  bool get isFollowing => _isFollowing;

  /// Why the last follow was refused, or null.
  Object? get followError => _followError;

  /// Forgets [followError], for a form that opens afresh.
  void clearFollowError() {
    if (_followError == null) return;
    _followError = null;
    notifyListeners();
  }

  /// Whether the signed-in account hides calendar [calendarId]'s events.
  bool isHidden(int calendarId) => _hidden.contains(calendarId);

  /// The followed calendar [calendarId], or null for the household's own.
  FollowedCalendar? byId(int calendarId) {
    for (final calendar in _calendars) {
      if (calendar.id == calendarId) return calendar;
    }
    return null;
  }

  /// The calendars as the Sync dialog's rows show them.
  List<FollowedCalendarItem> get items => [
    for (final calendar in _calendars)
      FollowedCalendarItem(
        id: calendar.id,
        name: calendar.name,
        colorIndex: calendar.colorIndex,
        visible: !_hidden.contains(calendar.id),
        lastUpdated: calendar.lastFetchedAt,
        failing: calendar.failing,
      ),
  ];

  /// Loads the list and the account's hidden calendars.
  Future<void> load() async {
    _isLoading = true;
    notifyListeners();
    try {
      await Future.wait([_loadList(), _loadHidden()]);
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> _loadList() async {
    try {
      _calendars = await listFollowed();
      _isAvailable = true;
      _error = null;
    } on ApiException catch (e) {
      // A Quark from before #4882 has no such route.
      if (e.statusCode == 404) {
        _isAvailable = false;
        _calendars = const [];
        _error = null;
      } else {
        _error = e;
      }
    } catch (e) {
      _error = e;
    }
  }

  Future<void> _loadHidden() async {
    try {
      _hidden = hiddenIn(await loadMySettings());
    } catch (_) {
      // Without the settings, what was hidden stays hidden and the rest
      // shows; the list's own load reports a Quark out of reach.
    }
  }

  /// The ids of the followed calendars the account hides, from its
  /// [settings]. The morning summary (#4852) leaves their events out too.
  static Set<int> hiddenIn(Map<String, dynamic> settings) => {
    for (final id in settings[_hiddenKey] as List<dynamic>? ?? const [])
      if (id is int) id,
  };

  /// Follows the calendar at [link], called [name]. Returns whether it went
  /// through; a refusal is [followError].
  Future<bool> follow(String link, String name) async {
    _isFollowing = true;
    _followError = null;
    notifyListeners();
    try {
      final added = await followCalendar(link, name);
      _calendars = [..._calendars.where((c) => c.id != added.id), added]
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      unawaited(onEventsChanged?.call());
      return true;
    } catch (e) {
      _followError = e;
      return false;
    } finally {
      _isFollowing = false;
      notifyListeners();
    }
  }

  /// Renames calendar [id] to [name]. Throws what the Quark threw.
  Future<void> rename(int id, String name) =>
      _replace(updateFollowed(id, name: name), reload: false);

  /// Draws calendar [id]'s events in color [colorIndex]. Throws what the
  /// Quark threw.
  Future<void> recolor(int id, int colorIndex) =>
      _replace(updateFollowed(id, colorIndex: colorIndex), reload: true);

  Future<void> _replace(
    Future<FollowedCalendar> update, {
    required bool reload,
  }) async {
    final updated = await update;
    _calendars = [
      for (final calendar in _calendars)
        calendar.id == updated.id ? updated : calendar,
    ];
    notifyListeners();
    if (reload) await onEventsChanged?.call();
  }

  /// Stops following calendar [id]; the Quark removes its events. Throws
  /// what the Quark threw.
  Future<void> unfollow(int id) async {
    await unfollowCalendar(id);
    _calendars = [
      for (final calendar in _calendars)
        if (calendar.id != id) calendar,
    ];
    notifyListeners();
    await onEventsChanged?.call();
  }

  /// Shows or hides calendar [id]'s events for this account on every
  /// device. Puts it back and throws when the save fails.
  Future<void> setVisible(int id, bool visible) async {
    final before = _hidden;
    _hidden = visible ? ({...before}..remove(id)) : {...before, id};
    notifyListeners();
    // Ids of calendars no longer followed are dropped as this saves.
    final known = {for (final calendar in _calendars) calendar.id};
    final saved = [
      for (final hidden in _hidden)
        if (known.contains(hidden)) hidden,
    ]..sort();
    try {
      await updateMySettings((current) {
        final next = {...current};
        if (saved.isEmpty) {
          next.remove(_hiddenKey);
        } else {
          next[_hiddenKey] = saved;
        }
        return next;
      });
    } catch (_) {
      _hidden = before;
      notifyListeners();
      rethrow;
    }
  }
}
