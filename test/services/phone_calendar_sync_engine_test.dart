import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/models/calendar_move.dart';
import 'package:quark/models/calendar_sync_delta.dart';
import 'package:quark/services/phone_calendar.dart';
import 'package:quark/services/phone_calendar_ledger_store.dart';
import 'package:quark/services/phone_calendar_sync_engine.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// In-memory fake of [PhoneCalendar] supporting both Android (`dirty`/`deleted`
/// tombstones) and iOS (`modified`, `occurrenceStarts`, cloud/iCloud store,
/// immediate disappearance on delete) behaviors.
class FakePhoneCalendar implements PhoneCalendar {
  FakePhoneCalendar({
    this.isSupported = true,
    this.currentAccess = PhoneCalendarAccess.allowed,
    this.defaultStore = PhoneCalendarStore.device,
    this.requireCloud = false,
    this.keepDeletedTombstones = true,
  });

  @override
  final bool isSupported;

  PhoneCalendarAccess currentAccess;
  PhoneCalendarStore defaultStore;
  bool requireCloud;
  bool keepDeletedTombstones;

  int _nextCalId = 1;
  int _nextEventId = 100;

  final Map<String, PhoneCalendarRef> calendars = {};
  final Map<String, List<PhoneCalendarEvent>> _eventsByCalendar = {};
  final StreamController<void> _changes = StreamController<void>.broadcast();

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<PhoneCalendarAccess> access() async => currentAccess;

  @override
  Future<PhoneCalendarAccess> requestAccess() async {
    if (currentAccess == PhoneCalendarAccess.notAsked) {
      currentAccess = PhoneCalendarAccess.allowed;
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
    _eventsByCalendar[id] = [];
    return ref;
  }

  @override
  Future<void> deleteCalendar(String id) async {
    calendars.remove(id);
    _eventsByCalendar.remove(id);
  }

  @override
  Future<List<PhoneCalendarEvent>> events(
    String calendarId, {
    required DateTime from,
    required DateTime to,
  }) async =>
      List<PhoneCalendarEvent>.from(_eventsByCalendar[calendarId] ?? const []);

  /// Live non-deleted master events currently in [calendarId].
  List<PhoneCalendarEvent> liveEvents(String calendarId) => [
    for (final e
        in _eventsByCalendar[calendarId] ?? const <PhoneCalendarEvent>[])
      if (!e.deleted && e.originalId == null) e,
  ];

  @override
  Future<String> saveEvent(String calendarId, PhoneCalendarEvent event) async {
    final list = _eventsByCalendar.putIfAbsent(calendarId, () => []);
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
    final list = _eventsByCalendar[calendarId];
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
    final list = _eventsByCalendar[calendarId];
    if (list == null) return;
    final idSet = ids.toSet();
    final updated = <PhoneCalendarEvent>[];
    for (final e in list) {
      if (e.id != null && idSet.contains(e.id)) {
        if (e.deleted) continue; // Purged on acknowledge.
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
    _eventsByCalendar[calendarId] = updated;
  }

  // --- Helpers simulating native user edits in Apple / Google Calendar ---

  String userAddEvent(String calendarId, PhoneCalendarEvent event) {
    final list = _eventsByCalendar.putIfAbsent(calendarId, () => []);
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

  void userEditEvent(
    String calendarId,
    String nativeId,
    PhoneCalendarEvent Function(PhoneCalendarEvent current) edit,
  ) {
    final list = _eventsByCalendar[calendarId]!;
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

  void userDeleteEvent(String calendarId, String nativeId) {
    final list = _eventsByCalendar[calendarId]!;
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

/// In-memory fake of Quark's `/api/v1/calendar/*` server endpoints with
/// monotonic `syncVersion`, scope-encoded cursors, `clientUid` deduplication,
/// soft-delete/restore, and `409` optimistic concurrency checks.
class FakeQuarkCalendarServer {
  FakeQuarkCalendarServer({this.caller = 'maya'});

  final String caller;
  int _nextId = 1;
  int _seq = 0;

  /// Optional hook invoked right before `updateEvent` checks
  /// `expectedSyncVersion` so tests can simulate concurrent mid-sync edits!
  void Function(int eventId)? onBeforeUpdate;

  final Map<int, CalendarEvent> _events = {};
  final Set<int> _softDeleted = {};
  final Map<int, int> _deletedAtVersion = {};
  final Map<String, int> _byClientUid = {};

  List<CalendarEvent> get liveEvents => [
    for (final e in _events.values)
      if (!_softDeleted.contains(e.id)) e,
  ]..sort((a, b) => a.id.compareTo(b.id));

  bool isDeleted(int id) => _softDeleted.contains(id);

  CalendarEvent seedEvent({
    required String title,
    required DateTime start,
    required DateTime end,
    bool allDay = false,
    String timeZone = '',
    String location = '',
    String notes = '',
    CalendarRepeat repeat = CalendarRepeat.none,
    int repeatInterval = 1,
    List<int> repeatWeekdays = const [],
    CalendarMonthlyBy repeatMonthlyBy = CalendarMonthlyBy.date,
    DateTime? repeatUntil,
    List<DateTime> excludedStarts = const [],
    int? reminderMinutes,
    int? colorIndex = 2,
    bool autoColor = false,
    String? owner,
    List<String> people = const [],
    bool household = false,
    CalendarEventKind kind = CalendarEventKind.event,
    bool isPrivate = false,
    DateTime? updatedAt,
  }) {
    final id = _nextId++;
    final version = ++_seq;
    final actualOwner = owner ?? caller;
    final mine = actualOwner == caller;
    final forMe =
        household ||
        people.contains(caller) ||
        (people.isEmpty && actualOwner == caller);
    final stored = CalendarEvent(
      id: id,
      title: title,
      location: location,
      notes: notes,
      start: start.toUtc(),
      end: end.toUtc(),
      allDay: allDay,
      timeZone: timeZone,
      repeat: repeat,
      repeatInterval: repeatInterval,
      repeatWeekdays: repeatWeekdays,
      repeatMonthlyBy: repeatMonthlyBy,
      repeatUntil: repeatUntil?.toUtc(),
      excludedStarts: [for (final s in excludedStarts) s.toUtc()],
      reminderMinutes: reminderMinutes,
      colorIndex: colorIndex,
      autoColor: autoColor,
      owner: actualOwner,
      mine: mine,
      people: people,
      household: household,
      forMe: forMe,
      kind: kind,
      isPrivate: isPrivate,
      syncVersion: version,
      updatedAt: updatedAt,
    );
    _events[id] = stored;
    return stored;
  }

  CalendarEvent serverEdit(
    int id,
    CalendarEvent Function(CalendarEvent current) edit,
  ) {
    final updated = edit(_events[id]!).copyWith(syncVersion: ++_seq);
    _events[id] = updated;
    return updated;
  }

  void serverSoftDelete(int id) {
    _softDeleted.add(id);
    final v = ++_seq;
    _deletedAtVersion[id] = v;
    _events[id] = _events[id]!.copyWith(syncVersion: v);
  }

  bool _matchesScope(
    CalendarEvent e, {
    required bool includeEveryone,
    required bool includePrivate,
  }) {
    if (e.isPrivate && e.owner != caller) return false;
    if (e.isPrivate && !includePrivate) return false;
    if (!includeEveryone && !e.forMe) return false;
    return true;
  }

  String _encodeCursor(int seq, bool includeEveryone, bool includePrivate) =>
      '$seq|$includeEveryone|$includePrivate';

  PhoneCalendarRemoteApi get api => PhoneCalendarRemoteApi(
    fetchSyncDelta:
        ({
          String? cursor,
          int? sinceSyncVersion,
          bool includeEveryone = false,
          bool includePrivate = false,
        }) async {
          final expectedScope = '$includeEveryone|$includePrivate';
          int? since;
          var reset = false;
          if (cursor != null && cursor.isNotEmpty) {
            final parts = cursor.split('|');
            if (parts.length == 3 &&
                '${parts[1]}|${parts[2]}' == expectedScope) {
              since = int.parse(parts[0]);
            } else {
              reset = true;
            }
          }

          if (since == null) {
            return CalendarSyncDelta(
              cursor: _encodeCursor(_seq, includeEveryone, includePrivate),
              reset: reset,
              events: [
                for (final e in liveEvents)
                  if (_matchesScope(
                    e,
                    includeEveryone: includeEveryone,
                    includePrivate: includePrivate,
                  ))
                    e,
              ],
              removedIds: const [],
            );
          }

          final changed = <CalendarEvent>[];
          final removed = <int>[];
          for (final e in _events.values) {
            if (e.syncVersion <= since) continue;
            if (_softDeleted.contains(e.id)) {
              removed.add(e.id);
            } else if (_matchesScope(
              e,
              includeEveryone: includeEveryone,
              includePrivate: includePrivate,
            )) {
              changed.add(e);
            } else {
              removed.add(e.id);
            }
          }
          return CalendarSyncDelta(
            cursor: _encodeCursor(_seq, includeEveryone, includePrivate),
            reset: false,
            events: changed,
            removedIds: removed,
          );
        },
    createEvent: (event, {String? clientUid}) async {
      if (clientUid != null && clientUid.isNotEmpty) {
        final existingId = _byClientUid[clientUid];
        if (existingId != null && !_softDeleted.contains(existingId)) {
          return _events[existingId]!;
        }
      }
      final created = seedEvent(
        title: event.title,
        location: event.location,
        notes: event.notes,
        start: event.start,
        end: event.end,
        allDay: event.allDay,
        timeZone: event.timeZone,
        repeat: event.repeat,
        repeatInterval: event.repeatInterval,
        repeatWeekdays: event.repeatWeekdays,
        repeatMonthlyBy: event.repeatMonthlyBy,
        repeatUntil: event.repeatUntil,
        excludedStarts: event.excludedStarts,
        reminderMinutes: event.reminderMinutes,
        colorIndex: event.autoColor ? null : event.colorIndex,
        autoColor: event.autoColor,
        people: event.people,
        household: event.household,
        kind: event.kind,
        isPrivate: event.isPrivate,
      );
      if (clientUid != null && clientUid.isNotEmpty) {
        _byClientUid[clientUid] = created.id;
      }
      return created;
    },
    updateEvent: (event, {int? expectedSyncVersion}) async {
      onBeforeUpdate?.call(event.id);
      final current = _events[event.id];
      if (current == null || _softDeleted.contains(event.id)) {
        throw const ApiException(404, 'save calendar event');
      }
      if (expectedSyncVersion != null &&
          current.syncVersion != expectedSyncVersion) {
        throw CalendarSyncConflictException(currentEvent: current);
      }
      final saved = current.copyWith(
        title: event.title,
        location: event.location,
        notes: event.notes,
        start: event.start,
        end: event.end,
        allDay: event.allDay,
        timeZone: event.timeZone,
        repeat: event.repeat,
        repeatInterval: event.repeatInterval,
        repeatWeekdays: event.repeatWeekdays,
        repeatMonthlyBy: event.repeatMonthlyBy,
        repeatUntil: event.repeatUntil,
        clearRepeatUntil: event.repeatUntil == null,
        excludedStarts: event.excludedStarts,
        reminderMinutes: event.reminderMinutes,
        clearReminder: event.reminderMinutes == null,
        kind: event.kind,
        syncVersion: ++_seq,
      );
      _events[event.id] = saved;
      return saved;
    },
    deleteEvent: (id, {int? expectedSyncVersion}) async {
      final current = _events[id];
      if (current == null || _softDeleted.contains(id)) {
        throw const ApiException(404, 'delete calendar event');
      }
      if (expectedSyncVersion != null &&
          current.syncVersion != expectedSyncVersion) {
        throw CalendarSyncConflictException(currentEvent: current);
      }
      serverSoftDelete(id);
    },
    updateOccurrence:
        ({
          required int id,
          required CalendarSeriesScope scope,
          required DateTime occurrenceStart,
          required CalendarEvent replacement,
          bool occurrenceAllDay = false,
          int? expectedSyncVersion,
        }) async {
          final current = _events[id]!;
          if (expectedSyncVersion != null &&
              current.syncVersion != expectedSyncVersion) {
            throw CalendarSyncConflictException(currentEvent: current);
          }
          final updatedSeries = current.copyWith(
            excludedStarts: [
              ...current.excludedStarts,
              occurrenceStart.toUtc(),
            ],
            syncVersion: ++_seq,
          );
          _events[id] = updatedSeries;
          final created = seedEvent(
            title: replacement.title,
            location: replacement.location,
            notes: replacement.notes,
            start: replacement.start,
            end: replacement.end,
            allDay: replacement.allDay,
            timeZone: replacement.timeZone,
            reminderMinutes: replacement.reminderMinutes,
            colorIndex: current.colorIndex,
            autoColor: current.autoColor,
            people: current.people,
            household: current.household,
            isPrivate: current.isPrivate,
          );
          return CalendarOccurrenceChange(
            series: updatedSeries,
            created: created,
          );
        },
    deleteOccurrence:
        ({
          required int id,
          required CalendarSeriesScope scope,
          required DateTime occurrenceStart,
          bool occurrenceAllDay = false,
          int? expectedSyncVersion,
        }) async {
          final current = _events[id]!;
          if (expectedSyncVersion != null &&
              current.syncVersion != expectedSyncVersion) {
            throw CalendarSyncConflictException(currentEvent: current);
          }
          final updatedSeries = current.copyWith(
            excludedStarts: [
              ...current.excludedStarts,
              occurrenceStart.toUtc(),
            ],
            syncVersion: ++_seq,
          );
          _events[id] = updatedSeries;
          return CalendarOccurrenceChange(series: updatedSeries);
        },
    restoreEvent: (id) async {
      if (!_softDeleted.contains(id)) {
        throw const ApiException(404, 'restore calendar event');
      }
      _softDeleted.remove(id);
      final restored = _events[id]!.copyWith(syncVersion: ++_seq);
      _events[id] = restored;
      return restored;
    },
  );
}

void main() {
  const host = 'https://quark.local';
  const account = 'maya';
  final fixedNow = DateTime.utc(2026, 12, 25, 12);

  late FakePhoneCalendar phone;
  late FakeQuarkCalendarServer server;
  late InMemoryPhoneCalendarLedgerStore store;
  late PhoneCalendarSyncEngine engine;

  setUp(() {
    phone = FakePhoneCalendar();
    server = FakeQuarkCalendarServer(caller: account);
    store = InMemoryPhoneCalendarLedgerStore();
    engine = PhoneCalendarSyncEngine(
      phoneCalendar: phone,
      ledgerStore: store,
      remote: server.api,
      clock: () => fixedNow,
    );
  });

  test(
    'hydrates active window + recurring masters, skipping aged-out one-offs',
    () async {
      // Active one-off within [now - 90d, now + 365d).
      server.seedEvent(
        title: 'Dentist',
        start: DateTime.utc(2027, 1, 5, 15),
        end: DateTime.utc(2027, 1, 5, 16),
        location: 'Main St',
      );
      // One-off 120 days ago -> outside active window.
      server.seedEvent(
        title: 'Old summer picnic',
        start: DateTime.utc(2026, 8, 1, 12),
        end: DateTime.utc(2026, 8, 1, 15),
      );
      // Recurring series started 2 years ago -> included!
      server.seedEvent(
        title: 'Trash night',
        start: DateTime.utc(2024, 1, 1, 20),
        end: DateTime.utc(2024, 1, 1, 20, 30),
        repeat: CalendarRepeat.weekly,
      );

      final result = await engine.enableSync(host: host, accountKey: account);
      expect(result.isHealthy, isTrue);
      expect(result.pulledCreates, 2);

      final calId = result.ledger.containerId!;
      final nativeTitles = [for (final e in phone.liveEvents(calId)) e.title];
      expect(nativeTitles, containsAll(['Dentist', 'Trash night']));
      expect(nativeTitles, isNot(contains('Old summer picnic')));

      // Second pass with no changes is an exact no-op.
      final second = await engine.sync(host: host, accountKey: account);
      expect(second.pulledCreates, 0);
      expect(second.pulledUpdates, 0);
      expect(second.pushedCreates, 0);
      expect(second.pushedUpdates, 0);
    },
  );

  test(
    'recreates missing container while enabled and re-hydrates without deleting from Quark',
    () async {
      for (var i = 1; i <= 8; i++) {
        server.seedEvent(
          title: 'Event $i',
          start: DateTime.utc(2027, 1, i, 10),
          end: DateTime.utc(2027, 1, i, 11),
        );
      }

      final initial = await engine.enableSync(host: host, accountKey: account);
      final oldCalId = initial.ledger.containerId!;
      expect(phone.liveEvents(oldCalId), hasLength(8));

      // Simulate OS / user deleting the entire Quark calendar container on phone.
      await phone.deleteCalendar(oldCalId);

      final recovered = await engine.sync(host: host, accountKey: account);
      expect(recovered.containerRecreated, isTrue);
      expect(recovered.bulkRemovalTripped, isFalse);
      expect(recovered.pushedDeletes, 0);
      expect(server.liveEvents, hasLength(8));

      final newCalId = recovered.ledger.containerId!;
      expect(newCalId, isNot(oldCalId));
      expect(phone.liveEvents(newCalId), hasLength(8));
    },
  );

  test('enforces scope toggles and iCloud private-event protection', () async {
    server.seedEvent(
      title: 'My checkup',
      start: DateTime.utc(2027, 1, 10, 9),
      end: DateTime.utc(2027, 1, 10, 10),
      people: const ['maya'],
    );
    server.seedEvent(
      title: 'Sam soccer',
      start: DateTime.utc(2027, 1, 11, 9),
      end: DateTime.utc(2027, 1, 11, 10),
      owner: 'sam',
      people: const ['sam'],
    );
    final secret = server.seedEvent(
      title: 'Private journal',
      start: DateTime.utc(2027, 1, 12, 9),
      end: DateTime.utc(2027, 1, 12, 10),
      isPrivate: true,
    );

    // 1. iCloud container refuses silent fallback, then once allowed defaults
    //    private events OFF even if not specified!
    phone.requireCloud = true;
    await expectLater(
      engine.enableSync(host: host, accountKey: account),
      throwsA(isA<PhoneCalendarNeedsCloud>()),
    );

    final cloudEnabled = await engine.enableSync(
      host: host,
      accountKey: account,
      allowCloud: true,
    );
    final calId = cloudEnabled.ledger.containerId!;
    expect(cloudEnabled.ledger.isCloudContainer, isTrue);
    expect(cloudEnabled.ledger.effectiveIncludePrivateEvents, isFalse);
    expect([
      for (final e in phone.liveEvents(calId)) e.title,
    ], unorderedEquals(['My checkup', 'Sam soccer']));

    // 2. Explicit opt-in on cloud allows private events onto phone.
    final optedIn = await engine.updateScope(
      host: host,
      accountKey: account,
      includePrivateEvents: true,
      cloudPrivateOptIn: true,
    );
    expect(optedIn.ledger.effectiveIncludePrivateEvents, isTrue);
    expect([
      for (final e in phone.liveEvents(calId)) e.title,
    ], contains('Private journal'));

    // 3. Turning off includeHouseholdEvents removes Sam's event from phone
    //    without deleting it on Quark!
    await engine.updateScope(
      host: host,
      accountKey: account,
      includeHouseholdEvents: false,
    );
    expect([
      for (final e in phone.liveEvents(calId)) e.title,
    ], unorderedEquals(['My checkup', 'Private journal']));
    expect([
      for (final e in server.liveEvents) e.title,
    ], contains('Sam soccer'));

    // 4. Turning off includePrivateEvents removes Private journal from phone
    //    without deleting it on Quark!
    await engine.updateScope(
      host: host,
      accountKey: account,
      includePrivateEvents: false,
    );
    expect([for (final e in phone.liveEvents(calId)) e.title], ['My checkup']);
    expect(server.isDeleted(secret.id), isFalse);

    // 5. If a shared event flips to private on Quark while private sync is off,
    //    it is removed from the phone on the next delta sync.
    final shared = server.liveEvents.firstWhere((e) => e.title == 'My checkup');
    server.serverEdit(shared.id, (e) => e.copyWith(isPrivate: true));
    await engine.sync(host: host, accountKey: account);
    expect(phone.liveEvents(calId), isEmpty);
    expect(server.isDeleted(shared.id), isFalse);
  });

  test(
    'server-only and native-only create/update/delete preserve Quark metadata and retry 409',
    () async {
      final vet = server.seedEvent(
        title: 'Vet',
        start: DateTime.utc(2027, 2, 1, 14),
        end: DateTime.utc(2027, 2, 1, 15),
        colorIndex: 4,
        autoColor: false,
        people: const ['maya', 'sam'],
      );
      final enabled = await engine.enableSync(host: host, accountKey: account);
      final calId = enabled.ledger.containerId!;

      // Native create -> pushed to Quark with clientUid idempotency.
      final nativeNewId = phone.userAddEvent(
        calId,
        PhoneCalendarEvent(
          title: 'Dentist via voice',
          location: 'Oak Ave',
          start: DateTime.utc(2027, 2, 3, 10),
          end: DateTime.utc(2027, 2, 3, 11),
        ),
      );
      final afterCreate = await engine.sync(host: host, accountKey: account);
      expect(afterCreate.pushedCreates, 1);
      final createdEntry = afterCreate.ledger.entryByNativeId(nativeNewId)!;
      expect(createdEntry.clientUid, isNotEmpty);

      // Native edit on Vet -> preserves colorIndex=4 and people=['maya', 'sam']!
      final vetNativeId =
          afterCreate.ledger.entriesByQuarkId[vet.id]!.nativeEventId;
      phone.userEditEvent(
        calId,
        vetNativeId,
        (cur) => PhoneCalendarEvent(
          id: cur.id,
          syncId: cur.syncId,
          title: 'Vet',
          location: 'Updated Clinic',
          notes: 'Bring vaccine card',
          start: cur.start,
          end: cur.end,
        ),
      );

      // Simulate a concurrent server edit on notes right as updateEvent fires
      // (causing a 409 Conflict that the engine must resolve & retry cleanly!).
      var injected409 = false;
      server.onBeforeUpdate = (eventId) {
        if (!injected409 && eventId == vet.id) {
          injected409 = true;
          server.serverEdit(
            vet.id,
            (e) => e.copyWith(
              start: DateTime.utc(2027, 2, 1, 16),
              end: DateTime.utc(2027, 2, 1, 17),
            ),
          );
        }
      };

      await engine.sync(host: host, accountKey: account);
      server.onBeforeUpdate = null;
      expect(injected409, isTrue);

      final updatedVet = server.liveEvents.firstWhere((e) => e.id == vet.id);
      // Non-conflicting concurrent 409 merged both Quark's new time and phone's
      // new location & notes, while preserving Quark-only metadata!
      expect(updatedVet.start, DateTime.utc(2027, 2, 1, 16));
      expect(updatedVet.location, 'Updated Clinic');
      expect(updatedVet.notes, 'Bring vaccine card');
      expect(updatedVet.colorIndex, 4);
      expect(updatedVet.people, ['maya', 'sam']);

      // Native delete on Dentist via voice -> soft-deletes on Quark & purges phone tombstone.
      phone.userDeleteEvent(calId, nativeNewId);
      final afterDelete = await engine.sync(host: host, accountKey: account);
      expect(afterDelete.pushedDeletes, 1);
      expect(server.isDeleted(createdEntry.quarkId), isTrue);

      // Server delete on Vet -> removes from phone.
      server.serverSoftDelete(vet.id);
      final afterServerDelete = await engine.sync(
        host: host,
        accountKey: account,
      );
      expect(afterServerDelete.pulledDeletes, 1);
      expect(phone.liveEvents(calId), isEmpty);
    },
  );

  test('edit beats delete in both directions', () async {
    final e1 = server.seedEvent(
      title: 'Flight',
      start: DateTime.utc(2027, 3, 1, 9),
      end: DateTime.utc(2027, 3, 1, 12),
    );
    final e2 = server.seedEvent(
      title: 'Hotel',
      start: DateTime.utc(2027, 3, 1, 15),
      end: DateTime.utc(2027, 3, 2, 11),
    );
    final enabled = await engine.enableSync(host: host, accountKey: account);
    final calId = enabled.ledger.containerId!;
    final n1 = enabled.ledger.entriesByQuarkId[e1.id]!.nativeEventId;
    final n2 = enabled.ledger.entriesByQuarkId[e2.id]!.nativeEventId;

    // Direction A: Quark edited e1, phone deleted n1 -> keep edited e1 on both!
    server.serverEdit(e1.id, (e) => e.copyWith(title: 'Flight UA 123'));
    phone.userDeleteEvent(calId, n1);

    // Direction B: Phone edited n2, Quark soft-deleted e2 -> restore & keep edited e2 on both!
    server.serverSoftDelete(e2.id);
    phone.userEditEvent(
      calId,
      n2,
      (cur) => PhoneCalendarEvent(
        id: cur.id,
        syncId: cur.syncId,
        title: 'Grand Hotel',
        start: cur.start,
        end: cur.end,
      ),
    );

    await engine.sync(host: host, accountKey: account);

    expect([
      for (final e in server.liveEvents) e.title,
    ], unorderedEquals(['Flight UA 123', 'Grand Hotel']));
    expect([
      for (final e in phone.liveEvents(calId)) e.title,
    ], unorderedEquals(['Flight UA 123', 'Grand Hotel']));
  });

  test(
    'both edited: creates "<title> (Conflict copy)" on divergent core edits, converges on equivalent or non-conflicting edits',
    () async {
      final core = server.seedEvent(
        title: 'Doctor',
        start: DateTime.utc(2027, 4, 10, 10),
        end: DateTime.utc(2027, 4, 10, 11),
      );
      final equivalent = server.seedEvent(
        title: 'Dinner',
        start: DateTime.utc(2027, 4, 11, 18),
        end: DateTime.utc(2027, 4, 11, 20),
      );
      final nonConflicting = server.seedEvent(
        title: 'Meeting',
        start: DateTime.utc(2027, 4, 12, 14),
        end: DateTime.utc(2027, 4, 12, 15),
      );

      final enabled = await engine.enableSync(host: host, accountKey: account);
      final calId = enabled.ledger.containerId!;

      // 1. Divergent time + title edit on `core` -> primary keeps Quark, phone copy saved as "(Conflict copy)".
      server.serverEdit(
        core.id,
        (e) => e.copyWith(
          title: 'Dr. Smith',
          start: DateTime.utc(2027, 4, 10, 11),
          end: DateTime.utc(2027, 4, 10, 12),
        ),
      );
      phone.userEditEvent(
        calId,
        enabled.ledger.entriesByQuarkId[core.id]!.nativeEventId,
        (cur) => PhoneCalendarEvent(
          id: cur.id,
          syncId: cur.syncId,
          title: 'Dr. Jones',
          start: DateTime.utc(2027, 4, 10, 13),
          end: DateTime.utc(2027, 4, 10, 14),
        ),
      );

      // 2. Equivalent title edit on both sides -> no duplicate!
      server.serverEdit(
        equivalent.id,
        (e) => e.copyWith(title: 'Family Dinner'),
      );
      phone.userEditEvent(
        calId,
        enabled.ledger.entriesByQuarkId[equivalent.id]!.nativeEventId,
        (cur) => PhoneCalendarEvent(
          id: cur.id,
          syncId: cur.syncId,
          title: 'Family Dinner',
          start: cur.start,
          end: cur.end,
        ),
      );

      // 3. Non-conflicting edits (Quark changed time, phone added location) -> merge with no duplicate!
      server.serverEdit(
        nonConflicting.id,
        (e) => e.copyWith(
          start: DateTime.utc(2027, 4, 12, 15),
          end: DateTime.utc(2027, 4, 12, 16),
        ),
      );
      phone.userEditEvent(
        calId,
        enabled.ledger.entriesByQuarkId[nonConflicting.id]!.nativeEventId,
        (cur) => PhoneCalendarEvent(
          id: cur.id,
          syncId: cur.syncId,
          title: cur.title,
          location: 'Room 302',
          start: cur.start,
          end: cur.end,
        ),
      );

      final res = await engine.sync(host: host, accountKey: account);
      expect(res.conflictCopiesCreated, 1);

      final serverTitles = [for (final e in server.liveEvents) e.title];
      expect(
        serverTitles,
        unorderedEquals([
          'Dr. Smith',
          'Dr. Jones (Conflict copy)',
          'Family Dinner',
          'Meeting',
        ]),
      );
      expect([
        for (final e in phone.liveEvents(calId)) e.title,
      ], unorderedEquals(serverTitles));

      final mergedMeeting = server.liveEvents.firstWhere(
        (e) => e.title == 'Meeting',
      );
      expect(mergedMeeting.start, DateTime.utc(2027, 4, 12, 15));
      expect(mergedMeeting.location, 'Room 302');
    },
  );

  test(
    'maps omitted-year 1604 birthdays to current-year yearly native events and preserves 1604 unless made non-recurring',
    () async {
      final birthday = server.seedEvent(
        title: "Ada's birthday",
        start: DateTime.utc(1604, 5, 10),
        end: DateTime.utc(1604, 5, 11),
        allDay: true,
        repeat: CalendarRepeat.yearly,
        kind: CalendarEventKind.birthday,
        reminderMinutes: -540,
      );
      final leapAnniversary = server.seedEvent(
        title: "Sam and Lee's anniversary",
        start: DateTime.utc(1604, 2, 29),
        end: DateTime.utc(1604, 3, 1),
        allDay: true,
        repeat: CalendarRepeat.yearly,
        kind: CalendarEventKind.anniversary,
      );

      final enabled = await engine.enableSync(host: host, accountKey: account);
      final calId = enabled.ledger.containerId!;

      final birthdayNativeId =
          enabled.ledger.entriesByQuarkId[birthday.id]!.nativeEventId;
      final nativeBirthday = phone
          .liveEvents(calId)
          .firstWhere((e) => e.id == birthdayNativeId);
      // Projected to current year (2026) natively on the phone!
      expect(nativeBirthday.start, DateTime.utc(2026, 5, 10));
      expect(nativeBirthday.allDay, isTrue);
      expect(nativeBirthday.repeat?.frequency, PhoneCalendarFrequency.yearly);

      // Leap-day 1604-02-29 in non-leap 2026 projects to 2024-02-29 so Feb 29 stays valid.
      final leapNativeId =
          enabled.ledger.entriesByQuarkId[leapAnniversary.id]!.nativeEventId;
      final nativeLeap = phone
          .liveEvents(calId)
          .firstWhere((e) => e.id == leapNativeId);
      expect(nativeLeap.start, DateTime.utc(2024, 2, 29));

      // Editing reminder/title on phone while still yearly recurring preserves 1604 & birthday kind!
      phone.userEditEvent(
        calId,
        birthdayNativeId,
        (cur) => PhoneCalendarEvent(
          id: cur.id,
          syncId: cur.syncId,
          title: "Ada Lovelace's birthday",
          start: cur.start,
          end: cur.end,
          allDay: true,
          repeat: cur.repeat,
          reminderMinutes: -480,
        ),
      );
      await engine.sync(host: host, accountKey: account);

      final savedBirthday = server.liveEvents.firstWhere(
        (e) => e.id == birthday.id,
      );
      expect(savedBirthday.start.year, 1604);
      expect(savedBirthday.start.month, 5);
      expect(savedBirthday.start.day, 10);
      expect(savedBirthday.kind, CalendarEventKind.birthday);
      expect(savedBirthday.title, "Ada Lovelace's birthday");
      expect(savedBirthday.reminderMinutes, -480);

      // Changing to a specific non-recurring year drops 1604 and converts to ordinary event.
      phone.userEditEvent(
        calId,
        birthdayNativeId,
        (cur) => PhoneCalendarEvent(
          id: cur.id,
          syncId: cur.syncId,
          title: 'Ada party 2027',
          start: DateTime.utc(2027, 5, 10),
          end: DateTime.utc(2027, 5, 11),
          allDay: true,
          repeat: null,
        ),
      );
      await engine.sync(host: host, accountKey: account);

      final nonRecurring = server.liveEvents.firstWhere(
        (e) => e.id == birthday.id,
      );
      expect(nonRecurring.start, DateTime.utc(2027, 5, 10));
      expect(nonRecurring.repeat, CalendarRepeat.none);
      expect(nonRecurring.kind, CalendarEventKind.event);
    },
  );

  test(
    'propagates recurring series rules, cancelled/modified occurrence exceptions, and skips unsupported repeats',
    () async {
      final series = server.seedEvent(
        title: 'Standup',
        start: DateTime.utc(2027, 1, 4, 9),
        end: DateTime.utc(2027, 1, 4, 9, 30),
        repeat: CalendarRepeat.weekly,
        repeatWeekdays: const [DateTime.monday, DateTime.wednesday],
      );

      final enabled = await engine.enableSync(host: host, accountKey: account);
      final calId = enabled.ledger.containerId!;
      final seriesNativeId =
          enabled.ledger.entriesByQuarkId[series.id]!.nativeEventId;

      // 1. Cancel Jan 6 occurrence and modify Jan 11 occurrence on phone, plus
      //    add a native event with an unsupported repeat rule (`supported: false`).
      phone.userAddEvent(
        calId,
        PhoneCalendarEvent(
          title: 'Standup',
          start: DateTime.utc(2027, 1, 6, 9),
          end: DateTime.utc(2027, 1, 6, 9, 30),
          originalId: seriesNativeId,
          originalStart: DateTime.utc(2027, 1, 6, 9),
          canceled: true,
        ),
      );
      phone.userAddEvent(
        calId,
        PhoneCalendarEvent(
          title: 'Late Standup',
          start: DateTime.utc(2027, 1, 11, 10),
          end: DateTime.utc(2027, 1, 11, 10, 30),
          originalId: seriesNativeId,
          originalStart: DateTime.utc(2027, 1, 11, 9),
        ),
      );
      final unsupportedNativeId = phone.userAddEvent(
        calId,
        PhoneCalendarEvent(
          title: '3-count class',
          start: DateTime.utc(2027, 1, 15, 18),
          end: DateTime.utc(2027, 1, 15, 19),
          repeat: const PhoneCalendarRepeat(
            frequency: PhoneCalendarFrequency.weekly,
            supported: false,
          ),
        ),
      );

      final res = await engine.sync(host: host, accountKey: account);

      // Both Jan 6 (cancelled) and Jan 11 (modified into standalone one-off) are
      // now in the series's excludedStarts on Quark, and Late Standup exists!
      final updatedSeries = server.liveEvents.firstWhere(
        (e) => e.id == series.id,
      );
      expect(
        updatedSeries.excludedStarts,
        containsAll([
          DateTime.utc(2027, 1, 6, 9),
          DateTime.utc(2027, 1, 11, 9),
        ]),
      );
      expect(
        server.liveEvents.any(
          (e) =>
              e.title == 'Late Standup' &&
              e.start == DateTime.utc(2027, 1, 11, 10),
        ),
        isTrue,
      );

      // Unsupported repeat rule was left intact on phone and listed in skippedNativeEvents.
      expect(res.ledger.skippedNativeEvents.single.title, '3-count class');
      expect(
        phone.liveEvents(calId).any((e) => e.id == unsupportedNativeId),
        isTrue,
      );
      expect(server.liveEvents.any((e) => e.title == '3-count class'), isFalse);
    },
  );

  test(
    'bulk-wipe circuit breaker trips at > 5 and >= 50%, and supports restore or confirm delete',
    () async {
      for (var i = 1; i <= 10; i++) {
        server.seedEvent(
          title: 'Appointment $i',
          start: DateTime.utc(2027, 2, i, 10),
          end: DateTime.utc(2027, 2, i, 11),
        );
      }

      final enabled = await engine.enableSync(host: host, accountKey: account);
      final calId = enabled.ledger.containerId!;
      final entries = enabled.ledger.entries;
      expect(entries, hasLength(10));

      // Delete 6 of 10 (> 5 AND 60% >= 50%) on the phone while container exists.
      for (final entry in entries.take(6)) {
        phone.userDeleteEvent(calId, entry.nativeEventId);
      }

      final tripped = await engine.sync(host: host, accountKey: account);
      expect(tripped.bulkRemovalTripped, isTrue);
      expect(tripped.pushedDeletes, 0);
      expect(tripped.pendingBulkRemoval?.count, 6);
      // Zero events deleted on Quark!
      expect(server.liveEvents, hasLength(10));

      // Another automatic sync pass keeps all 6 protected!
      final stillPaused = await engine.sync(host: host, accountKey: account);
      expect(stillPaused.pushedDeletes, 0);
      expect(stillPaused.pendingBulkRemoval?.count, 6);
      expect(server.liveEvents, hasLength(10));

      // Option A: Restore to phone puts all 6 back onto the phone!
      final restored = await engine.restoreBulkRemovedToPhone(
        host: host,
        accountKey: account,
      );
      expect(restored.pendingBulkRemoval, isNull);
      expect(phone.liveEvents(calId), hasLength(10));
      expect(server.liveEvents, hasLength(10));

      // Now trip again (delete 7 of 10) and choose Option B: Confirm delete from Quark!
      for (final entry in restored.ledger.entries.take(7)) {
        phone.userDeleteEvent(calId, entry.nativeEventId);
      }
      final tripped2 = await engine.sync(host: host, accountKey: account);
      expect(tripped2.pendingBulkRemoval?.count, 7);
      expect(server.liveEvents, hasLength(10));

      final confirmed = await engine.confirmBulkDeleteFromQuark(
        host: host,
        accountKey: account,
      );
      expect(confirmed.pendingBulkRemoval, isNull);
      expect(server.liveEvents, hasLength(3));
      expect(phone.liveEvents(calId), hasLength(3));
    },
  );

  test(
    'disableSync deletes native container and wipes ledger without deleting Quark events',
    () async {
      server.seedEvent(
        title: 'Keep on Quark',
        start: DateTime.utc(2027, 1, 20, 10),
        end: DateTime.utc(2027, 1, 20, 11),
      );
      final enabled = await engine.enableSync(host: host, accountKey: account);
      final calId = enabled.ledger.containerId!;
      expect(await phone.calendar(calId), isNotNull);

      await engine.disableSync(host: host, accountKey: account);

      expect(await phone.calendar(calId), isNull);
      final afterLedger = await store.read(host: host, accountKey: account);
      expect(afterLedger.enabled, isFalse);
      expect(afterLedger.containerId, isNull);
      expect(afterLedger.entries, isEmpty);
      expect(server.liveEvents.single.title, 'Keep on Quark');
    },
  );
}
