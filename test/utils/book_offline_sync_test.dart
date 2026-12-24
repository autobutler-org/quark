import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/local_reading_place.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/utils/book_offline_sync.dart';
import 'package:quark/utils/error_text.dart';

void main() {
  const scope = 'https://quark.local\u0000alice';

  group('resolveBookOfflinePosition', () {
    test('newer local timestamp wins and requests pushLocal', () {
      final merge = resolveBookOfflinePosition(
        local: LocalReadingPlace(
          locator: '{"chapter":5,"block":2,"offset":0}',
          progress: 0.5,
          updatedAt: DateTime.utc(2026, 6, 1, 12, 0),
          deviceName: 'Phone',
          pendingSync: true,
        ),
        remote: ReadingState(
          locator: '{"chapter":2,"block":0,"offset":0}',
          progress: 0.2,
          updatedAt: DateTime.utc(2026, 6, 1, 10, 0),
          deviceName: 'Tablet',
        ),
        remoteReachable: true,
      );

      expect(merge.resolution, BookOfflinePositionResolution.pushLocal);
      expect(merge.winningLocator, '{"chapter":5,"block":2,"offset":0}');
      expect(merge.winningProgress, 0.5);
    });

    test('newer remote timestamp wins conflict and requests adoptRemote', () {
      final merge = resolveBookOfflinePosition(
        local: LocalReadingPlace(
          locator: '{"chapter":3,"block":0,"offset":0}',
          progress: 0.3,
          updatedAt: DateTime.utc(2026, 6, 1, 10, 0),
          deviceName: 'Phone',
          pendingSync: true,
        ),
        remote: ReadingState(
          locator: '{"chapter":8,"block":1,"offset":0}',
          progress: 0.8,
          updatedAt: DateTime.utc(2026, 6, 1, 11, 30),
          deviceName: 'Tablet',
        ),
        remoteReachable: true,
      );

      expect(merge.resolution, BookOfflinePositionResolution.adoptRemote);
      expect(merge.winningLocator, '{"chapter":8,"block":1,"offset":0}');
      expect(merge.winningDeviceName, 'Tablet');
    });

    test('offline keeps local position when Quark is unreachable', () {
      final merge = resolveBookOfflinePosition(
        local: LocalReadingPlace(
          locator: '{"page":42,"y":0.1}',
          progress: 0.42,
          updatedAt: DateTime.utc(2026, 6, 1, 10, 0),
          pendingSync: true,
        ),
        remote: null,
        remoteReachable: false,
      );

      expect(merge.resolution, BookOfflinePositionResolution.keepLocal);
      expect(merge.winningLocator, '{"page":42,"y":0.1}');
    });

    test(
      'remote unread clears local cache when local has no unsynced reads',
      () {
        final merge = resolveBookOfflinePosition(
          local: LocalReadingPlace(
            locator: '{"chapter":2,"block":0,"offset":0}',
            progress: 0.2,
            updatedAt: DateTime.utc(2026, 6, 1, 10, 0),
            pendingSync: false,
          ),
          remote: const ReadingState(),
          remoteReachable: true,
        );

        expect(merge.resolution, BookOfflinePositionResolution.clearLocal);
      },
    );
  });

  group('BookOfflineSyncManager', () {
    test(
      'pushes newer offline place with clientUpdatedAt and clears pendingSync',
      () async {
        final localStore = <String, LocalReadingPlace>{
          'Books/novel.epub': LocalReadingPlace(
            locator: '{"chapter":6,"block":0,"offset":0}',
            progress: 0.6,
            updatedAt: DateTime.utc(2026, 6, 1, 14, 0),
            deviceName: 'Phone',
            pendingSync: true,
          ),
        };
        DateTime? sentClientUpdatedAt;

        final manager = BookOfflineSyncManager(
          listPendingPlaces: ({scope}) async => [
            for (final entry in localStore.entries)
              if (entry.value.pendingSync)
                BookOfflinePendingPlace(relPath: entry.key, place: entry.value),
          ],
          pushReadingState:
              (
                relPath, {
                serial,
                required locator,
                required progress,
                deviceName,
                clientUpdatedAt,
              }) async {
                sentClientUpdatedAt = clientUpdatedAt;
                return ReadingState(
                  locator: locator,
                  progress: progress,
                  deviceName: deviceName ?? '',
                  updatedAt: clientUpdatedAt,
                );
              },
          writeLocalPlace: (relPath, place, {serial, scope}) async {
            localStore[relPath] = place;
          },
          deleteLocalPlace: (relPath, {serial, scope}) async {
            localStore.remove(relPath);
          },
        );

        final report = await manager.syncPending(scope: scope);

        expect(sentClientUpdatedAt, DateTime.utc(2026, 6, 1, 14, 0));
        expect(report.pushedCount, 1);
        expect(report.conflictAdoptedCount, 0);
        expect(report.remainingCount, 0);
        expect(localStore['Books/novel.epub']?.pendingSync, isFalse);
        expect(localStore['Books/novel.epub']?.progress, 0.6);
      },
    );

    test(
      'adopts winning remote position when server holds a newer read (conflict)',
      () async {
        final localStore = <String, LocalReadingPlace>{
          'Books/novel.epub': LocalReadingPlace(
            locator: '{"chapter":3,"block":0,"offset":0}',
            progress: 0.3,
            updatedAt: DateTime.utc(2026, 6, 1, 10, 0),
            deviceName: 'Phone',
            pendingSync: true,
          ),
        };

        final manager = BookOfflineSyncManager(
          listPendingPlaces: ({scope}) async => [
            BookOfflinePendingPlace(
              relPath: 'Books/novel.epub',
              place: localStore['Books/novel.epub']!,
            ),
          ],
          // Server LWW guard rejects the 10:00 offline push and returns the
          // 11:00 read from another device.
          pushReadingState:
              (
                relPath, {
                serial,
                required locator,
                required progress,
                deviceName,
                clientUpdatedAt,
              }) async => ReadingState(
                locator: '{"chapter":9,"block":4,"offset":0}',
                progress: 0.9,
                deviceName: 'Living room tablet',
                updatedAt: DateTime.utc(2026, 6, 1, 11, 0),
              ),
          writeLocalPlace: (relPath, place, {serial, scope}) async {
            localStore[relPath] = place;
          },
          deleteLocalPlace: (relPath, {serial, scope}) async {
            localStore.remove(relPath);
          },
        );

        final report = await manager.syncPending(scope: scope);

        expect(report.conflictAdoptedCount, 1);
        expect(report.pushedCount, 0);
        final updated = localStore['Books/novel.epub']!;
        expect(updated.locator, '{"chapter":9,"block":4,"offset":0}');
        expect(updated.progress, 0.9);
        expect(updated.deviceName, 'Living room tablet');
        expect(updated.pendingSync, isFalse);
      },
    );

    test(
      'clears stale pending place and notifies when book was removed on server (404)',
      () async {
        final localStore = <String, LocalReadingPlace>{
          'Books/deleted.epub': LocalReadingPlace(
            locator: '{"chapter":1,"block":0,"offset":0}',
            progress: 0.1,
            updatedAt: DateTime.utc(2026, 6, 1, 10, 0),
            pendingSync: true,
          ),
          'Books/still_there.pdf': LocalReadingPlace(
            locator: '{"page":5,"y":0.0}',
            progress: 0.5,
            updatedAt: DateTime.utc(2026, 6, 1, 10, 5),
            pendingSync: true,
          ),
        };
        final removedOnServer = <String>[];

        final manager = BookOfflineSyncManager(
          listPendingPlaces: ({scope}) async => [
            for (final entry in localStore.entries)
              BookOfflinePendingPlace(relPath: entry.key, place: entry.value),
          ],
          pushReadingState:
              (
                relPath, {
                serial,
                required locator,
                required progress,
                deviceName,
                clientUpdatedAt,
              }) async {
                if (relPath == 'Books/deleted.epub') {
                  throw ApiException(404, 'save the reading place');
                }
                return ReadingState(
                  locator: locator,
                  progress: progress,
                  updatedAt: clientUpdatedAt,
                );
              },
          writeLocalPlace: (relPath, place, {serial, scope}) async {
            localStore[relPath] = place;
          },
          deleteLocalPlace: (relPath, {serial, scope}) async {
            localStore.remove(relPath);
          },
          onBookRemovedOnServer: (relPath, {serial}) async {
            removedOnServer.add(relPath);
          },
        );

        final report = await manager.syncPending(scope: scope);

        expect(report.removedOnServerCount, 1);
        expect(report.pushedCount, 1);
        expect(removedOnServer, ['Books/deleted.epub']);
        expect(localStore.containsKey('Books/deleted.epub'), isFalse);
        expect(localStore['Books/still_there.pdf']?.pendingSync, isFalse);
      },
    );

    test(
      'stops pass early and keeps pending entries when connection drops',
      () async {
        final localStore = <String, LocalReadingPlace>{
          'Books/one.epub': LocalReadingPlace(
            locator: '{"chapter":1,"block":0,"offset":0}',
            progress: 0.2,
            updatedAt: DateTime.utc(2026, 6, 1, 10, 0),
            pendingSync: true,
          ),
          'Books/two.epub': LocalReadingPlace(
            locator: '{"chapter":2,"block":0,"offset":0}',
            progress: 0.4,
            updatedAt: DateTime.utc(2026, 6, 1, 10, 5),
            pendingSync: true,
          ),
        };
        var pushCalls = 0;

        final manager = BookOfflineSyncManager(
          listPendingPlaces: ({scope}) async => [
            for (final entry in localStore.entries)
              BookOfflinePendingPlace(relPath: entry.key, place: entry.value),
          ],
          pushReadingState:
              (
                relPath, {
                serial,
                required locator,
                required progress,
                deviceName,
                clientUpdatedAt,
              }) async {
                pushCalls++;
                throw Exception('offline');
              },
          writeLocalPlace: (relPath, place, {serial, scope}) async {
            localStore[relPath] = place;
          },
          deleteLocalPlace: (relPath, {serial, scope}) async {
            localStore.remove(relPath);
          },
          isConnectionError: (_) => true,
        );

        final report = await manager.syncPending(scope: scope);

        expect(pushCalls, 1);
        expect(report.remainingCount, 2);
        expect(localStore['Books/one.epub']?.pendingSync, isTrue);
        expect(localStore['Books/two.epub']?.pendingSync, isTrue);
      },
    );
  });
}
