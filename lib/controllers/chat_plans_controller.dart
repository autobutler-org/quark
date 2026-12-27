import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/models/calendar_person.dart';
import 'package:quark/models/chat_plan.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/calendar_service.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark/models/new_event_reminders.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The calendar events the open channel's polls ask about (#5639), read from
/// Calendar with this account's own access.
///
/// - [show] says which events are on screen, and reads the ones not read yet.
/// - [refresh] reads them all again, after the calendar changed.
/// - [itemFor] is a plan as `QuarkPollCard` draws it: the event as it stands,
///   marked moved or canceled against what the message says was planned. While
///   Calendar can't say, because the event is still loading, the read failed,
///   or this account has no Calendar, it is what was planned.
/// - [saveEvent], [listPeople] and [reminderMinutes] are what planning one
///   needs.
///
/// An event another account made private is as gone as a deleted one: the
/// Quark answers 404 for both.
class ChatPlansController extends ChangeNotifier with SafeNotifier {
  /// Builds the controller. Tests pass fakes for the service calls.
  ChatPlansController({
    Future<CalendarEvent> Function(int id) getEvent = CalendarService.getEvent,
    this.saveEvent = _saveEvent,
    this.listPeople = CalendarService.listPeople,
    Future<Map<String, dynamic>> Function() loadMySettings =
        SettingsService.getMySettings,
    bool Function()? hasCalendar,
  }) : _getEvent = getEvent,
       _loadMySettings = loadMySettings,
       _hasCalendar =
           hasCalendar ?? (() => AppSettings.instance.hasApp(AppId.calendar));

  final Future<CalendarEvent> Function(int id) _getEvent;
  final Future<Map<String, dynamic>> Function() _loadMySettings;
  final bool Function() _hasCalendar;

  /// Creates an event, or with an id replaces that event's fields.
  final Future<CalendarEvent> Function(CalendarEventDraft draft, {int? id})
  saveEvent;

  /// The household, whom an event can be for.
  final Future<List<CalendarPerson>> Function() listPeople;

  Set<int> _shown = const {};
  final Map<int, CalendarEvent> _events = {};
  final Set<int> _gone = {};

  /// Counts the reads of each event, so an answer that a newer read has
  /// overtaken is dropped.
  final Map<int, int> _reads = {};

  /// Whether this account can plan events and see how they stand.
  bool get hasCalendar => _hasCalendar();

  /// The reminder this account starts a new event with, the app's default
  /// when its settings can't be read.
  Future<int?> reminderMinutes() async {
    try {
      return NewEventReminders.fromSettings(await _loadMySettings()).timed;
    } catch (e) {
      debugPrint('chat: no reminder default: $e');
      return NewEventReminders.defaults.timed;
    }
  }

  /// Makes [eventIds] the events on screen, reads the new ones, and forgets
  /// the ones no longer there.
  void show(Set<int> eventIds) {
    if (setEquals(eventIds, _shown)) return;
    final added = eventIds.difference(_shown);
    _shown = eventIds;
    _events.removeWhere((id, _) => !eventIds.contains(id));
    _gone.retainAll(eventIds);
    for (final id in added) {
      unawaited(_read(id));
    }
  }

  /// Reads every event on screen again. Never throws.
  Future<void> refresh() => Future.wait([for (final id in _shown) _read(id)]);

  Future<void> _read(int id) async {
    if (!hasCalendar) return;
    final read = _reads.update(id, (n) => n + 1, ifAbsent: () => 1);
    bool isCurrent() => _reads[id] == read && _shown.contains(id);
    try {
      final event = await _getEvent(id);
      if (!isCurrent()) return;
      _events[id] = event;
      _gone.remove(id);
    } catch (e) {
      if (!isCurrent()) return;
      if (e is! ApiException || e.statusCode != 404) {
        // The card keeps what it last knew; the next change reads again.
        debugPrint('chat: event $id: $e');
        return;
      }
      _events.remove(id);
      _gone.add(id);
    }
    notifyListeners();
  }

  /// [plan] as its card draws it.
  ChatPlanItem itemFor(ChatPlan plan) {
    final event = _events[plan.eventId];
    if (event == null) {
      return plannedItem(plan, isCanceled: _gone.contains(plan.eventId));
    }
    final now = ChatPlan.of(event).time;
    return ChatPlanItem(
      title: event.title,
      time: now,
      location: event.location,
      movedFrom: now == plan.time ? null : plan.time,
    );
  }

  /// [plan] as its message says it was planned.
  static ChatPlanItem plannedItem(ChatPlan plan, {bool isCanceled = false}) =>
      ChatPlanItem(
        title: plan.title,
        time: plan.time,
        location: plan.location,
        isCanceled: isCanceled,
      );

  static Future<CalendarEvent> _saveEvent(
    CalendarEventDraft draft, {
    int? id,
  }) => CalendarService.saveEvent(draft, id: id);
}
