import 'dart:async';

import 'package:quark/services/phone_calendar.dart';

/// In-memory fake of [PhoneCalendar] supporting both Android (`dirty`/`deleted`
/// tombstones) and iOS (`modified`, cloud/iCloud store, immediate disappearance
/// on delete) behaviors.
class FakePhoneCalendar implements PhoneCalendar {
  /// Creates an in-memory phone calendar fake.
  FakePhoneCalendar({
    this.isSupported = true,
    this.currentAccess = PhoneCalendarAccess.allowed,
    this.grantOnRequest = PhoneCalendarAccess.allowed,
    this.defaultStore = PhoneCalendarStore.device,
    this.requireCloud = false,
    this.keepDeletedTombstones = true,
  });

  @override
  final bool isSupported;

  /// Access reported by [access].
  PhoneCalendarAccess currentAccess;

  /// Access granted when [requestAccess] runs from [PhoneCalendarAccess.notAsked].
  PhoneCalendarAccess grantOnRequest;

  /// Store used when creating a calendar without [requireCloud].
  PhoneCalendarStore defaultStore;

  /// Whether [createCalendar] throws [PhoneCalendarNeedsCloud] unless allowed.
  bool requireCloud;

  /// Whether [userDeleteEvent] retains Android deleted tombstones.
  bool keepDeletedTombstones;

  /// Number of calls to [requestAccess].
  int requestAccessCalls = 0;

  int _nextCalId = 1;
  int _nextEventId = 100;

  /// Created calendars keyed by calendar id.
  final Map<String, PhoneCalendarRef> calendars = {};

  /// Events stored per calendar id.
  final Map<String, List<PhoneCalendarEvent>> eventsByCalendar = {};

  final StreamController<void> _changes = StreamController<void>.broadcast();

  /// Notifies listeners of a simulated native calendar change.
  void emitChange() => _changes.add(null);

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<PhoneCalendarAccess> access() async => currentAccess;

  @override
  Future<PhoneCalendarAccess> requestAccess() async {
    requestAccessCalls++;
    if (currentAccess == PhoneCalendarAccess.notAsked) {
      currentAccess = grantOnRequest;
    }
    return currentAccess;
  }

  @override
  Future<PhoneCalendarRef?> calendar(String id) async => calendars[id];

  @override
  Future<PhoneCalendarRef> createCalendar({
    required String title,
    bool allowCloud = false,
  }) async {
    if (requireCloud && !allowCloud) {
      throw const PhoneCalendarNeedsCloud();
    }
    final id = 'cal-${_nextCalId++}';
    final ref = PhoneCalendarRef(
      id: id,
      store: requireCloud ? PhoneCalendarStore.cloud : defaultStore,
    );
    calendars[id] = ref;
    eventsByCalendar[id] = [];
    return ref;
  }

  @override
  Future<void> deleteCalendar(String id) async {
    calendars.remove(id);
    eventsByCalendar.remove(id);
  }

  @override
  Future<List<PhoneCalendarEvent>> events(
    String calendarId, {
    required DateTime from,
    required DateTime to,
  }) async =>
      List<PhoneCalendarEvent>.from(eventsByCalendar[calendarId] ?? const []);

  /// Live non-deleted master events currently in [calendarId].
  List<PhoneCalendarEvent> liveEvents(String calendarId) => [
    for (final e
        in eventsByCalendar[calendarId] ?? const <PhoneCalendarEvent>[])
      if (!e.deleted && e.originalId == null) e,
  ];

  @override
  Future<String> saveEvent(String calendarId, PhoneCalendarEvent event) async {
    final list = eventsByCalendar.putIfAbsent(calendarId, () => []);
    final id = event.id ?? 'native-${_nextEventId++}';
    final stored = PhoneCalendarEvent(
      id: id,
      syncId: event.syncId,
      title: event.title,
      location: event.location,
      notes: event.notes,
      start: event.start.toUtc(),
      end: event.end.toUtc(),
      allDay: event.allDay,
      timeZone: event.timeZone,
      repeat: event.repeat,
      excludedStarts: List<DateTime>.from(event.excludedStarts),
      reminderMinutes: event.reminderMinutes,
      originalId: event.originalId,
      originalStart: event.originalStart?.toUtc(),
      canceled: event.canceled,
      dirty: false,
      deleted: false,
      modified: event.modified,
    );
    final idx = list.indexWhere(
      (e) => e.id == id && e.originalStart == stored.originalStart,
    );
    if (idx >= 0) {
      list[idx] = stored;
    } else {
      list.add(stored);
    }
    return id;
  }

  @override
  Future<void> deleteEvent(String calendarId, PhoneCalendarEvent event) async {
    final list = eventsByCalendar[calendarId];
    if (list == null) return;
    if (event.originalId != null && event.originalStart != null) {
      list.removeWhere(
        (e) =>
            e.originalId == event.originalId &&
            e.originalStart == event.originalStart,
      );
      return;
    }
    list.removeWhere((e) => e.id == event.id);
  }

  @override
  Future<void> acknowledge(String calendarId, List<String> ids) async {
    final list = eventsByCalendar[calendarId];
    if (list == null) return;
    final idSet = ids.toSet();
    final updated = <PhoneCalendarEvent>[];
    for (final e in list) {
      if (e.id != null && idSet.contains(e.id)) {
        if (e.deleted) continue;
        updated.add(
          PhoneCalendarEvent(
            id: e.id,
            syncId: e.syncId,
            title: e.title,
            location: e.location,
            notes: e.notes,
            start: e.start,
            end: e.end,
            allDay: e.allDay,
            timeZone: e.timeZone,
            repeat: e.repeat,
            excludedStarts: e.excludedStarts,
            reminderMinutes: e.reminderMinutes,
            originalId: e.originalId,
            originalStart: e.originalStart,
            canceled: e.canceled,
            dirty: false,
            deleted: false,
            modified: e.modified,
          ),
        );
      } else {
        updated.add(e);
      }
    }
    eventsByCalendar[calendarId] = updated;
  }

  /// Simulates the user adding [event] in the phone's calendar app.
  String userAddEvent(String calendarId, PhoneCalendarEvent event) {
    final list = eventsByCalendar.putIfAbsent(calendarId, () => []);
    final id = event.id ?? 'user-${_nextEventId++}';
    list.add(
      PhoneCalendarEvent(
        id: id,
        syncId: event.syncId,
        title: event.title,
        location: event.location,
        notes: event.notes,
        start: event.start.toUtc(),
        end: event.end.toUtc(),
        allDay: event.allDay,
        timeZone: event.timeZone,
        repeat: event.repeat,
        excludedStarts: event.excludedStarts,
        reminderMinutes: event.reminderMinutes,
        originalId: event.originalId,
        originalStart: event.originalStart?.toUtc(),
        canceled: event.canceled,
        dirty: true,
        deleted: false,
        modified: event.modified,
      ),
    );
    return id;
  }

  /// Simulates the user editing [nativeId] in the phone's calendar app.
  void userEditEvent(
    String calendarId,
    String nativeId,
    PhoneCalendarEvent Function(PhoneCalendarEvent current) edit,
  ) {
    final list = eventsByCalendar[calendarId]!;
    final idx = list.indexWhere(
      (e) => e.id == nativeId && e.originalId == null,
    );
    final next = edit(list[idx]);
    list[idx] = PhoneCalendarEvent(
      id: nativeId,
      syncId: next.syncId,
      title: next.title,
      location: next.location,
      notes: next.notes,
      start: next.start.toUtc(),
      end: next.end.toUtc(),
      allDay: next.allDay,
      timeZone: next.timeZone,
      repeat: next.repeat,
      excludedStarts: next.excludedStarts,
      reminderMinutes: next.reminderMinutes,
      dirty: true,
      deleted: false,
      modified: next.modified,
    );
  }

  /// Simulates the user deleting [nativeId] in the phone's calendar app.
  void userDeleteEvent(String calendarId, String nativeId) {
    final list = eventsByCalendar[calendarId]!;
    final idx = list.indexWhere(
      (e) => e.id == nativeId && e.originalId == null,
    );
    if (idx < 0) return;
    if (!keepDeletedTombstones || list[idx].syncId == null) {
      list.removeAt(idx);
      return;
    }
    final cur = list[idx];
    list[idx] = PhoneCalendarEvent(
      id: cur.id,
      syncId: cur.syncId,
      title: cur.title,
      location: cur.location,
      notes: cur.notes,
      start: cur.start,
      end: cur.end,
      allDay: cur.allDay,
      timeZone: cur.timeZone,
      repeat: cur.repeat,
      excludedStarts: cur.excludedStarts,
      reminderMinutes: cur.reminderMinutes,
      dirty: true,
      deleted: true,
    );
  }
}
