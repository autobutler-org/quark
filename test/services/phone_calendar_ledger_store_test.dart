import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/phone_calendar_sync_ledger.dart';
import 'package:quark/services/phone_calendar_ledger_store.dart';
import 'package:quark/services/phone_calendar_ledger_store_io.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  void runStoreContract(
    String label,
    Future<PhoneCalendarLedgerStore> Function() buildStore,
  ) {
    group(label, () {
      test('strictly isolates ledgers by (normalizedHost, accountKey)', () async {
        final store = await buildStore();

        final homeAlice = PhoneCalendarSyncLedger(
          host: 'HTTPS://Quark-Home.local/',
          accountKey: ' alice ',
          enabled: true,
          containerId: 'cal-home-alice',
          containerAccountType: 'local',
          containerAccountName: 'Quark',
          sinceCursor: 'cursor-a',
          lastSyncVersion: 12,
          entries: const [
            PhoneCalendarLedgerEntry(
              quarkId: 1,
              nativeEventId: 'n-1',
              syncVersion: 12,
              remoteFingerprint: 'r-1',
              nativeFingerprint: 'p-1',
              lastTitle: 'Dentist',
            ),
          ],
        );
        final homeBob = PhoneCalendarSyncLedger(
          host: 'https://quark-home.local',
          accountKey: 'bob',
          enabled: true,
          containerId: 'cal-home-bob',
          sinceCursor: 'cursor-b',
          lastSyncVersion: 3,
        );
        final cabinAlice = PhoneCalendarSyncLedger(
          host: 'https://quark-cabin.local:8443',
          accountKey: 'alice',
          enabled: false,
          containerId: 'cal-cabin-alice',
        );

        await store.write(homeAlice);
        await store.write(homeBob);
        await store.write(cabinAlice);

        // Trailing slashes, whitespace, and uppercase host normalize to the
        // exact same scope.
        final readHomeAlice = await store.read(
          host: 'https://quark-home.local///',
          accountKey: 'alice',
        );
        expect(readHomeAlice.normalizedHost, 'https://quark-home.local');
        expect(readHomeAlice.accountKey, 'alice');
        expect(readHomeAlice.enabled, isTrue);
        expect(readHomeAlice.containerId, 'cal-home-alice');
        expect(readHomeAlice.sinceCursor, 'cursor-a');
        expect(readHomeAlice.lastSyncVersion, 12);
        expect(readHomeAlice.entries.single.lastTitle, 'Dentist');

        final readHomeBob = await store.read(
          host: 'https://quark-home.local',
          accountKey: 'bob',
        );
        expect(readHomeBob.containerId, 'cal-home-bob');
        expect(readHomeBob.entries, isEmpty);

        final readCabinAlice = await store.read(
          host: 'https://quark-cabin.local:8443',
          accountKey: 'alice',
        );
        expect(readCabinAlice.containerId, 'cal-cabin-alice');
        expect(readCabinAlice.enabled, isFalse);

        // Wiping one account leaves sibling account and sibling host untouched.
        await store.wipe(host: 'https://quark-home.local', accountKey: 'alice');
        final wipedAlice = await store.read(
          host: 'https://quark-home.local',
          accountKey: 'alice',
        );
        expect(wipedAlice.enabled, isFalse);
        expect(wipedAlice.containerId, isNull);
        expect(wipedAlice.entries, isEmpty);

        expect(
          (await store.read(
            host: 'https://quark-home.local',
            accountKey: 'bob',
          )).containerId,
          'cal-home-bob',
        );
        expect(
          (await store.read(
            host: 'https://quark-cabin.local:8443',
            accountKey: 'alice',
          )).containerId,
          'cal-cabin-alice',
        );

        // Wiping an entire host removes all accounts on that host only.
        await store.write(homeAlice);
        await store.wipeHost('https://QUARK-HOME.local/');
        expect(
          (await store.read(
            host: 'https://quark-home.local',
            accountKey: 'bob',
          )).containerId,
          isNull,
        );
        expect(
          (await store.read(
            host: 'https://quark-cabin.local:8443',
            accountKey: 'alice',
          )).containerId,
          'cal-cabin-alice',
        );
      });

      test(
        'enforces cloud vs local private-event defaults and round-trips full state',
        () async {
          final store = await buildStore();

          // Local container defaults includeHouseholdEvents=true and
          // includePrivateEvents=true.
          final localDefault = PhoneCalendarSyncLedger(
            host: 'https://quark.local',
            accountKey: 'maya',
            isCloudContainer: false,
          );
          expect(localDefault.includeHouseholdEvents, isTrue);
          expect(localDefault.includePrivateEvents, isTrue);
          expect(localDefault.effectiveIncludePrivateEvents, isTrue);

          // Cloud/iCloud container defaults includePrivateEvents=false and
          // blocks private events unless cloudPrivateOptIn is explicitly set.
          final cloudGuarded = PhoneCalendarSyncLedger(
            host: 'https://quark.local',
            accountKey: 'maya',
            isCloudContainer: true,
            includePrivateEvents: true,
            cloudPrivateOptIn: false,
          );
          expect(cloudGuarded.includePrivateEvents, isFalse);
          expect(cloudGuarded.effectiveIncludePrivateEvents, isFalse);

          final cloudOptedIn = cloudGuarded.copyWith(
            includePrivateEvents: true,
            cloudPrivateOptIn: true,
          );
          expect(cloudOptedIn.effectiveIncludePrivateEvents, isTrue);

          final syncedAt = DateTime.utc(2026, 12, 25, 10, 15);
          final full = PhoneCalendarSyncLedger(
            host: 'https://quark.local',
            accountKey: 'maya',
            enabled: true,
            containerId: 'icloud-cal-1',
            containerAccountType: 'iCloud',
            containerAccountName: 'maya@icloud.com',
            isCloudContainer: true,
            includeHouseholdEvents: false,
            includePrivateEvents: true,
            cloudPrivateOptIn: true,
            sinceCursor: 'tok-99',
            lastSyncVersion: 99,
            lastSyncedAt: syncedAt,
            pendingBulkRemoval: PendingBulkRemoval(
              detectedAt: syncedAt,
              items: const [
                PendingBulkRemovedItem(
                  quarkId: 42,
                  nativeEventId: 'ek-42',
                  syncVersion: 88,
                  lastTitle: 'Piano',
                  isPrivate: true,
                ),
              ],
            ),
            skippedNativeEvents: [
              PhoneCalendarSkippedEvent(
                nativeEventId: 'ek-odd',
                title: 'Odd rule',
                start: DateTime.utc(2026, 12, 30),
                allDay: true,
              ),
            ],
            lastConflictCopiesCreated: 1,
            entries: [
              PhoneCalendarLedgerEntry(
                quarkId: 7,
                nativeEventId: 'ek-7',
                syncVersion: 99,
                remoteFingerprint: 'rfp-7',
                nativeFingerprint: 'nfp-7',
                isPrivate: true,
                clientUid: 'phone:abc:7',
                lastTitle: "Ada's birthday",
                nativeModifiedAt: syncedAt,
                snapshot: PhoneCalendarSyncSnapshot(
                  title: "Ada's birthday",
                  start: DateTime.utc(1604, 5, 10),
                  end: DateTime.utc(1604, 5, 11),
                  allDay: true,
                  repeat: CalendarRepeat.yearly,
                  usesNoYearSentinel: true,
                  projectedStartYear: 2026,
                  kind: CalendarEventKind.birthday,
                  isPrivate: true,
                  people: const ['maya'],
                ),
              ),
            ],
          );

          await store.write(full);
          final roundTripped = await store.read(
            host: 'https://quark.local',
            accountKey: 'maya',
          );
          expect(roundTripped.enabled, isTrue);
          expect(roundTripped.containerId, 'icloud-cal-1');
          expect(roundTripped.containerAccountType, 'iCloud');
          expect(roundTripped.containerAccountName, 'maya@icloud.com');
          expect(roundTripped.isCloudContainer, isTrue);
          expect(roundTripped.includeHouseholdEvents, isFalse);
          expect(roundTripped.effectiveIncludePrivateEvents, isTrue);
          expect(roundTripped.sinceCursor, 'tok-99');
          expect(roundTripped.lastSyncVersion, 99);
          expect(roundTripped.lastSyncedAt, syncedAt);
          expect(roundTripped.pendingBulkRemoval?.count, 1);
          expect(
            roundTripped.pendingBulkRemoval?.items.single.lastTitle,
            'Piano',
          );
          expect(roundTripped.skippedNativeEvents.single.title, 'Odd rule');
          expect(roundTripped.lastConflictCopiesCreated, 1);
          final entry = roundTripped.entryByNativeId('ek-7')!;
          expect(entry.quarkId, 7);
          expect(entry.clientUid, 'phone:abc:7');
          expect(entry.isPrivate, isTrue);
          expect(entry.snapshot?.usesNoYearSentinel, isTrue);
          expect(entry.snapshot?.projectedStartYear, 2026);
          expect(entry.snapshot?.kind, CalendarEventKind.birthday);
        },
      );
    });
  }

  runStoreContract(
    'InMemoryPhoneCalendarLedgerStore',
    () async => InMemoryPhoneCalendarLedgerStore(),
  );

  group('FilePhoneCalendarLedgerStore atomic filesystem persistence', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('quark_cal_ledger_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    runStoreContract(
      'FilePhoneCalendarLedgerStore',
      () async =>
          FilePhoneCalendarLedgerStore(directoryProvider: () async => tempDir),
    );

    test(
      'serializes concurrent writes atomically with zero leftover .tmp files',
      () async {
        final store = FilePhoneCalendarLedgerStore(
          directoryProvider: () async => tempDir,
        );

        await Future.wait([
          for (var i = 1; i <= 15; i++)
            store.write(
              PhoneCalendarSyncLedger(
                host: 'https://quark.local',
                accountKey: 'maya',
                enabled: true,
                lastSyncVersion: i,
              ),
            ),
        ]);

        final finalLedger = await store.read(
          host: 'https://quark.local',
          accountKey: 'maya',
        );
        expect(finalLedger.lastSyncVersion, 15);

        final files = await tempDir.list().toList();
        expect(files.where((f) => f.path.endsWith('.tmp')), isEmpty);
        expect(files.where((f) => f.path.endsWith('.json')), hasLength(1));
      },
    );

    test(
      'recovers cleanly to an empty ledger if a file on disk is corrupt',
      () async {
        final store = FilePhoneCalendarLedgerStore(
          directoryProvider: () async => tempDir,
        );
        final id = phoneCalendarScopeStorageId(
          host: 'https://quark.local',
          accountKey: 'maya',
        );
        await File('${tempDir.path}/$id.json').writeAsString('{broken-json');

        final recovered = await store.read(
          host: 'https://quark.local',
          accountKey: 'maya',
        );
        expect(recovered.enabled, isFalse);
        expect(recovered.entries, isEmpty);
      },
    );
  });
}
