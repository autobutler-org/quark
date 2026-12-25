import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/phone_calendar_sync_controller.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/models/calendar_sync_delta.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/phone_calendar.dart';
import 'package:quark/services/phone_calendar_ledger_store.dart';
import 'package:quark/services/phone_calendar_sync_engine.dart';

class _TestPhoneCalendar implements PhoneCalendar {
  @override
  bool get isSupported => true;

  PhoneCalendarAccess accessState = PhoneCalendarAccess.notAsked;
  PhoneCalendarAccess grantOnRequest = PhoneCalendarAccess.allowed;
  bool requireCloud = false;
  int requestAccessCalls = 0;

  final Map<String, PhoneCalendarRef> calendars = {};
  final Map<String, List<PhoneCalendarEvent>> eventsByCal = {};
  final StreamController<void> changeStream =
      StreamController<void>.broadcast();
  int _nextId = 1;

  @override
  Stream<void> get changes => changeStream.stream;

  @override
  Future<PhoneCalendarAccess> access() async => accessState;

  @override
  Future<PhoneCalendarAccess> requestAccess() async {
    requestAccessCalls++;
    accessState = grantOnRequest;
    return accessState;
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
    final id = 'cal-${_nextId++}';
    final ref = PhoneCalendarRef(
      id: id,
      store: requireCloud
          ? PhoneCalendarStore.cloud
          : PhoneCalendarStore.device,
    );
    calendars[id] = ref;
    eventsByCal[id] = [];
    return ref;
  }

  @override
  Future<void> deleteCalendar(String id) async {
    calendars.remove(id);
    eventsByCal.remove(id);
  }

  @override
  Future<List<PhoneCalendarEvent>> events(
    String calendarId, {
    required DateTime from,
    required DateTime to,
  }) async =>
      List<PhoneCalendarEvent>.from(eventsByCal[calendarId] ?? const []);

  @override
  Future<String> saveEvent(String calendarId, PhoneCalendarEvent event) async {
    final list = eventsByCal.putIfAbsent(calendarId, () => []);
    final id = event.id ?? 'ev-${_nextId++}';
    final saved = PhoneCalendarEvent(
      id: id,
      syncId: event.syncId,
      title: event.title,
      location: event.location,
      notes: event.notes,
      start: event.start,
      end: event.end,
      allDay: event.allDay,
      timeZone: event.timeZone,
      repeat: event.repeat,
      excludedStarts: event.excludedStarts,
      reminderMinutes: event.reminderMinutes,
    );
    final idx = list.indexWhere((e) => e.id == id);
    if (idx >= 0) {
      list[idx] = saved;
    } else {
      list.add(saved);
    }
    return id;
  }

  @override
  Future<void> deleteEvent(String calendarId, PhoneCalendarEvent event) async {
    eventsByCal[calendarId]?.removeWhere((e) => e.id == event.id);
  }

  @override
  Future<void> acknowledge(String calendarId, List<String> ids) async {
    eventsByCal[calendarId]?.removeWhere(
      (e) => e.deleted && ids.contains(e.id),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const host = 'https://quark.local';
  const account = 'maya';
  final fixedClock = DateTime.utc(2026, 12, 25, 14);

  late _TestPhoneCalendar phone;
  late InMemoryPhoneCalendarLedgerStore store;
  late StreamController<FileEvent> serverEvents;
  late ValueNotifier<String?> session;
  late PhoneCalendarSyncScope? scope;
  late List<CalendarEvent> remoteEvents;
  late List<int> deletedOnRemote;
  Object? fetchError;
  int fetchCalls = 0;

  PhoneCalendarSyncController buildController({
    Duration debounce = const Duration(milliseconds: 20),
  }) {
    final engine = PhoneCalendarSyncEngine(
      phoneCalendar: phone,
      ledgerStore: store,
      clock: () => fixedClock,
      remote: PhoneCalendarRemoteApi(
        fetchSyncDelta:
            ({
              String? cursor,
              int? sinceSyncVersion,
              bool includeEveryone = false,
              bool includePrivate = false,
            }) async {
              fetchCalls++;
              if (fetchError != null) throw fetchError!;
              return CalendarSyncDelta(
                cursor: 'c-$fetchCalls-$includeEveryone-$includePrivate',
                reset: cursor == null,
                events: [
                  for (final e in remoteEvents)
                    if ((!e.isPrivate || includePrivate) &&
                        (includeEveryone || e.forMe))
                      e,
                ],
              );
            },
        createEvent: (event, {String? clientUid}) async {
          final created = event.copyWith(
            id: remoteEvents.length + 100,
            syncVersion: fetchCalls + 1,
          );
          remoteEvents.add(created);
          return created;
        },
        updateEvent: (event, {int? expectedSyncVersion}) async =>
            event.copyWith(syncVersion: event.syncVersion + 1),
        deleteEvent: (id, {int? expectedSyncVersion}) async {
          deletedOnRemote.add(id);
          remoteEvents.removeWhere((e) => e.id == id);
        },
        restoreEvent: (id) async => remoteEvents.firstWhere((e) => e.id == id),
      ),
    );
    return PhoneCalendarSyncController(
      engine: engine,
      phoneCalendar: phone,
      ledgerStore: store,
      currentScope: () => scope,
      serverEvents: () => serverEvents.stream,
      session: () => session,
      clock: () => fixedClock,
      changeDebounce: debounce,
    );
  }

  setUp(() {
    phone = _TestPhoneCalendar();
    store = InMemoryPhoneCalendarLedgerStore();
    serverEvents = StreamController<FileEvent>.broadcast();
    session = ValueNotifier<String?>('tok-1');
    scope = (host: host, accountKey: account, calendarTitle: 'Quark');
    remoteEvents = [
      CalendarEvent(
        id: 1,
        title: 'Checkup',
        start: DateTime.utc(2027, 1, 5, 10),
        end: DateTime.utc(2027, 1, 5, 11),
        forMe: true,
        syncVersion: 1,
      ),
    ];
    deletedOnRemote = [];
    fetchError = null;
    fetchCalls = 0;
  });

  tearDown(() async {
    await serverEvents.close();
  });

  test(
    'requests permission on enable, hydrates container, and debounces calendar_changed',
    () async {
      final controller = buildController();
      addTearDown(controller.dispose);
      await controller.start();

      expect(controller.isEnabled, isFalse);
      expect(controller.isHealthy, isFalse);

      final ok = await controller.setEnabled(true);
      expect(ok, isTrue);
      expect(phone.requestAccessCalls, 1);
      expect(controller.isEnabled, isTrue);
      expect(controller.isHealthy, isTrue);
      expect(controller.lastSyncedAt, fixedClock);
      expect(controller.statusMessage, 'Synced just now');
      expect(phone.calendars, hasLength(1));

      final beforeCalls = fetchCalls;
      serverEvents.add(const FileEvent(kind: 'calendar_changed', path: ''));
      serverEvents.add(const FileEvent(kind: 'calendar_changed', path: ''));
      await Future<void>.delayed(const Duration(milliseconds: 60));
      // Debounced burst into a single sync pass!
      expect(fetchCalls, beforeCalls + 1);
    },
  );

  test(
    'reports unhealthy when permission is revoked or fatal error occurs',
    () async {
      final controller = buildController();
      addTearDown(controller.dispose);
      await controller.start();
      await controller.setEnabled(true);
      expect(controller.isHealthy, isTrue);

      // Revoke permission in phone Settings.
      phone.accessState = PhoneCalendarAccess.denied;
      await controller.syncNow();
      expect(controller.isPermissionBlocked, isTrue);
      expect(controller.isHealthy, isFalse);
      expect(controller.statusMessage, contains('Calendar access is off'));

      // Restore permission, then simulate fatal server error.
      phone.accessState = PhoneCalendarAccess.allowed;
      fetchError = StateError('fatal failure');
      await controller.syncNow();
      expect(controller.hasFatalError, isTrue);
      expect(controller.isHealthy, isFalse);
    },
  );

  test(
    'handles iCloud container opt-in and guards private events until explicit opt-in',
    () async {
      phone.requireCloud = true;
      remoteEvents.add(
        CalendarEvent(
          id: 2,
          title: 'Secret therapy',
          start: DateTime.utc(2027, 1, 6, 10),
          end: DateTime.utc(2027, 1, 6, 11),
          forMe: true,
          isPrivate: true,
          syncVersion: 2,
        ),
      );

      final controller = buildController();
      addTearDown(controller.dispose);
      await controller.start();

      // First attempt without allowCloud flags needsCloudConfirmation.
      final firstTry = await controller.setEnabled(true);
      expect(firstTry, isFalse);
      expect(controller.needsCloudConfirmation, isTrue);
      expect(controller.isEnabled, isFalse);

      // User confirms Use iCloud calendar.
      final secondTry = await controller.setEnabled(true, allowCloud: true);
      expect(secondTry, isTrue);
      expect(controller.isCloudContainer, isTrue);
      expect(controller.includePrivateEvents, isFalse);

      final calId = phone.calendars.keys.single;
      expect([for (final e in phone.eventsByCal[calId]!) e.title], ['Checkup']);

      // Calling setIncludePrivateEvents(true) without allowCloudOptIn keeps it off!
      await controller.setIncludePrivateEvents(true);
      expect(controller.includePrivateEvents, isFalse);

      // Explicit opt-in includes private events.
      await controller.setIncludePrivateEvents(true, allowCloudOptIn: true);
      expect(controller.includePrivateEvents, isTrue);
      expect([
        for (final e in phone.eventsByCal[calId]!) e.title,
      ], containsAll(['Checkup', 'Secret therapy']));
    },
  );

  test(
    'resolves bulk removal via restoreBulkToPhone and confirmBulkDelete',
    () async {
      remoteEvents = [
        for (var i = 1; i <= 8; i++)
          CalendarEvent(
            id: i,
            title: 'Item $i',
            start: DateTime.utc(2027, 1, i, 10),
            end: DateTime.utc(2027, 1, i, 11),
            forMe: true,
            syncVersion: i,
          ),
      ];

      final controller = buildController();
      addTearDown(controller.dispose);
      await controller.start();
      await controller.setEnabled(true);

      final calId = phone.calendars.keys.single;
      expect(phone.eventsByCal[calId], hasLength(8));

      // Wipe 7 of 8 events on the phone (> 5 and >= 50%).
      phone.eventsByCal[calId]!.removeRange(0, 7);
      await controller.syncNow();
      expect(controller.pendingBulkRemovalCount, 7);
      expect(deletedOnRemote, isEmpty);

      await controller.restoreBulkToPhone();
      expect(controller.pendingBulkRemovalCount, 0);
      expect(phone.eventsByCal[calId], hasLength(8));

      // Wipe 6 events again and confirm bulk delete from Quark.
      phone.eventsByCal[calId]!.removeRange(0, 6);
      await controller.syncNow();
      expect(controller.pendingBulkRemovalCount, 6);

      await controller.confirmBulkDelete();
      expect(controller.pendingBulkRemovalCount, 0);
      expect(deletedOnRemote, hasLength(6));
    },
  );

  test(
    'deletes native container and wipes ledger on disable and on sign-out',
    () async {
      final controller = buildController();
      addTearDown(controller.dispose);
      await controller.start();
      await controller.setEnabled(true);
      expect(phone.calendars, hasLength(1));

      // Disable removes container and wipes ledger.
      await controller.setEnabled(false);
      expect(phone.calendars, isEmpty);
      expect(controller.isEnabled, isFalse);
      expect(
        (await store.read(host: host, accountKey: account)).enabled,
        isFalse,
      );

      // Re-enable, then sign out -> deletes container and wipes ledger automatically.
      await controller.setEnabled(true);
      expect(phone.calendars, hasLength(1));

      scope = null;
      session.value = null;
      await pumpEventQueue();

      expect(phone.calendars, isEmpty);
      expect(
        (await store.read(host: host, accountKey: account)).enabled,
        isFalse,
      );
    },
  );
}
