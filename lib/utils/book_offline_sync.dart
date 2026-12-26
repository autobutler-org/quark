import 'package:flutter/foundation.dart';
import 'package:quark/models/local_reading_place.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';

/// How a local reading place and a Quark reading state merge (#4920,
/// Decision 5: newer `updatedAt` timestamp wins).
enum BookOfflinePositionResolution {
  /// Local place is newer (or tied with `pendingSync`) and should be pushed to
  /// the Quark.
  pushLocal,

  /// Quark state is newer and should replace the local cached place.
  adoptRemote,

  /// Quark answered unread and local has no unsynced reads, so local cache
  /// should be cleared.
  clearLocal,

  /// Quark is unreachable; keep reading from the local cached place.
  keepLocal,

  /// Both sides agree and nothing needs to change.
  alreadyInSync,
}

/// Result of comparing a local cached place and a Quark reading state.
@immutable
class BookOfflinePositionMerge {
  /// Creates a merge outcome.
  const BookOfflinePositionMerge({
    required this.resolution,
    this.winningLocator = '',
    this.winningProgress = 0,
    this.winningUpdatedAt,
    this.winningDeviceName = '',
  });

  /// Chosen reconciliation action.
  final BookOfflinePositionResolution resolution;

  /// Locator of the winning side, or empty when unread/cleared.
  final String winningLocator;

  /// Progress of the winning side (0..1).
  final double winningProgress;

  /// UTC timestamp of the winning side, or null when unread.
  final DateTime? winningUpdatedAt;

  /// Device name that recorded the winning side.
  final String winningDeviceName;
}

/// Resolves a local cached reading place against a Quark reading state using
/// the design doc's Last-Write-Wins rule on `updatedAt` (Decision 5).
BookOfflinePositionMerge resolveBookOfflinePosition({
  required LocalReadingPlace? local,
  required ReadingState? remote,
  required bool remoteReachable,
}) {
  final hasLocal = local != null && local.locator.isNotEmpty;
  final hasRemote = remote != null && remote.locator.isNotEmpty;

  if (hasLocal && hasRemote) {
    final localTime = local.updatedAt.toUtc();
    final remoteTime = remote.updatedAt?.toUtc();
    final bool localWins;
    if (remoteTime != null) {
      if (localTime.isAfter(remoteTime)) {
        localWins = true;
      } else if (remoteTime.isAfter(localTime)) {
        localWins = false;
      } else {
        localWins = local.pendingSync;
      }
    } else {
      localWins = local.pendingSync;
    }

    if (localWins) {
      return BookOfflinePositionMerge(
        resolution: BookOfflinePositionResolution.pushLocal,
        winningLocator: local.locator,
        winningProgress: local.progress,
        winningUpdatedAt: localTime,
        winningDeviceName: local.deviceName,
      );
    }
    if (remote.locator == local.locator &&
        remote.progress == local.progress &&
        !local.pendingSync) {
      return BookOfflinePositionMerge(
        resolution: BookOfflinePositionResolution.alreadyInSync,
        winningLocator: remote.locator,
        winningProgress: remote.progress,
        winningUpdatedAt: remoteTime,
        winningDeviceName: remote.deviceName,
      );
    }
    return BookOfflinePositionMerge(
      resolution: BookOfflinePositionResolution.adoptRemote,
      winningLocator: remote.locator,
      winningProgress: remote.progress,
      winningUpdatedAt: remoteTime,
      winningDeviceName: remote.deviceName,
    );
  }

  if (hasLocal) {
    if (remoteReachable && !local.pendingSync) {
      return const BookOfflinePositionMerge(
        resolution: BookOfflinePositionResolution.clearLocal,
      );
    }
    if (local.pendingSync) {
      return BookOfflinePositionMerge(
        resolution: remoteReachable
            ? BookOfflinePositionResolution.pushLocal
            : BookOfflinePositionResolution.keepLocal,
        winningLocator: local.locator,
        winningProgress: local.progress,
        winningUpdatedAt: local.updatedAt.toUtc(),
        winningDeviceName: local.deviceName,
      );
    }
    return BookOfflinePositionMerge(
      resolution: BookOfflinePositionResolution.keepLocal,
      winningLocator: local.locator,
      winningProgress: local.progress,
      winningUpdatedAt: local.updatedAt.toUtc(),
      winningDeviceName: local.deviceName,
    );
  }

  if (hasRemote) {
    return BookOfflinePositionMerge(
      resolution: BookOfflinePositionResolution.adoptRemote,
      winningLocator: remote.locator,
      winningProgress: remote.progress,
      winningUpdatedAt: remote.updatedAt?.toUtc(),
      winningDeviceName: remote.deviceName,
    );
  }

  return const BookOfflinePositionMerge(
    resolution: BookOfflinePositionResolution.alreadyInSync,
  );
}

/// One unsynced local reading place waiting to flush to the Quark.
@immutable
class BookOfflinePendingPlace {
  /// Creates a pending place entry.
  const BookOfflinePendingPlace({
    required this.relPath,
    required this.place,
    this.serial = '',
  });

  /// Canonical files-relative path of the book.
  final String relPath;

  /// Drive serial on the Quark; empty for built-in storage.
  final String serial;

  /// Cached local reading place with `pendingSync == true`.
  final LocalReadingPlace place;

  /// Stable book key matching `Book.key`.
  String get bookKey => serial.isEmpty ? relPath : '${serial}_$relPath';
}

/// Outcome of syncing one pending reading position back to the Quark.
enum BookOfflineSyncItemOutcome {
  /// Local place won and was saved on the Quark.
  pushedLocal,

  /// Quark held a strictly newer place from another device; adopted locally.
  adoptedRemoteConflict,

  /// Book was removed (or access revoked) on the Quark (`404`); cleared local
  /// pending state.
  removedOnServer,

  /// Connection dropped; left pending for the next reconnect.
  deferredOffline,

  /// Non-connection server error; left pending for retry.
  failed,
}

/// Summary of one [BookOfflineSyncManager.syncPending] pass.
@immutable
class BookOfflineSyncReport {
  /// Creates a sync report.
  const BookOfflineSyncReport({required this.outcomes});

  /// Per-book sync outcomes keyed by [BookOfflinePendingPlace.bookKey].
  final Map<String, BookOfflineSyncItemOutcome> outcomes;

  /// Count of entries successfully pushed from this device.
  int get pushedCount => outcomes.values
      .where((o) => o == BookOfflineSyncItemOutcome.pushedLocal)
      .length;

  /// Count of entries resolved by adopting a newer server state.
  int get conflictAdoptedCount => outcomes.values
      .where((o) => o == BookOfflineSyncItemOutcome.adoptedRemoteConflict)
      .length;

  /// Count of entries whose book was missing or revoked on the server.
  int get removedOnServerCount => outcomes.values
      .where((o) => o == BookOfflineSyncItemOutcome.removedOnServer)
      .length;

  /// Count of entries still waiting to sync because the Quark was unreachable
  /// or returned an error.
  int get remainingCount => outcomes.values
      .where(
        (o) =>
            o == BookOfflineSyncItemOutcome.deferredOffline ||
            o == BookOfflineSyncItemOutcome.failed,
      )
      .length;
}

/// Lists all pending local reading places for [scope].
typedef ListPendingPlacesFn =
    Future<List<BookOfflinePendingPlace>> Function({String? scope});

/// Pushes a reading place to `PUT /api/v1/reading`, including [clientUpdatedAt]
/// so the Quark enforces Last-Write-Wins atomically.
typedef PushReadingStateFn =
    Future<ReadingState> Function(
      String relPath, {
      String? serial,
      required String locator,
      required double progress,
      String? deviceName,
      DateTime? clientUpdatedAt,
    });

/// Persists an updated local reading place for [scope].
typedef WriteLocalPlaceScopedFn =
    Future<void> Function(
      String relPath,
      LocalReadingPlace place, {
      String? serial,
      String? scope,
    });

/// Deletes a cached local reading place for [scope].
typedef DeleteLocalPlaceScopedFn =
    Future<void> Function(String relPath, {String? serial, String? scope});

/// Hook notified when the Quark answers `404` for a book during sync-back
/// (deleted or access revoked).
typedef BookRemovedOnServerFn =
    Future<void> Function(String relPath, {String? serial});

/// Pure-Dart sync-back coordinator that flushes unsynced local reading
/// positions to the Quark when connection returns (#4920, Decision 5).
class BookOfflineSyncManager {
  /// Creates a sync manager with injected storage and API functions.
  BookOfflineSyncManager({
    required this.listPendingPlaces,
    required this.pushReadingState,
    required this.writeLocalPlace,
    required this.deleteLocalPlace,
    this.onBookRemovedOnServer,
    this.isBookNotFound = _defaultIsBookNotFound,
    this.isConnectionError = isQuarkUnreachableError,
  });

  /// Reads all unsynced local places for the active account scope.
  final ListPendingPlacesFn listPendingPlaces;

  /// Calls `PUT /api/v1/reading` with `clientUpdatedAt`.
  final PushReadingStateFn pushReadingState;

  /// Persists the reconciled local place (`pendingSync: false`).
  final WriteLocalPlaceScopedFn writeLocalPlace;

  /// Removes stale pending places for deleted or revoked books.
  final DeleteLocalPlaceScopedFn deleteLocalPlace;

  /// Optional callback when the Quark reports a book gone (`404`).
  final BookRemovedOnServerFn? onBookRemovedOnServer;

  /// Predicate identifying a missing/revoked book error (HTTP 404).
  final bool Function(Object error) isBookNotFound;

  /// Predicate identifying a transient network/unreachable error.
  final bool Function(Object error) isConnectionError;

  static bool _defaultIsBookNotFound(Object error) =>
      error is ApiException && error.statusCode == 404;

  /// Flushes every pending reading place under [scope].
  ///
  /// - Sends `clientUpdatedAt` so the server enforces LWW (`updated_at <=
  ///   excluded.updated_at`).
  /// - If the server returns a strictly newer winning state from another
  ///   device, adopts it locally (`adoptedRemoteConflict`) so Books shows the
  ///   winning progress immediately.
  /// - If the server returns `404`, clears the local pending place and invokes
  ///   [onBookRemovedOnServer] (`removedOnServer`).
  /// - If a connection error occurs, stops the pass early and marks remaining
  ///   entries `deferredOffline` so they flush on the next reconnect.
  Future<BookOfflineSyncReport> syncPending({required String scope}) async {
    final pending = await listPendingPlaces(scope: scope);
    if (pending.isEmpty) {
      return const BookOfflineSyncReport(outcomes: {});
    }

    final outcomes = <String, BookOfflineSyncItemOutcome>{};
    var offline = false;

    for (final item in pending) {
      if (offline) {
        outcomes[item.bookKey] = BookOfflineSyncItemOutcome.deferredOffline;
        continue;
      }

      final serial = item.serial.isEmpty ? null : item.serial;
      final local = item.place;
      try {
        final stored = await pushReadingState(
          item.relPath,
          serial: serial,
          locator: local.locator,
          progress: local.progress,
          deviceName: local.deviceName.isEmpty ? null : local.deviceName,
          clientUpdatedAt: local.updatedAt.toUtc(),
        );

        final remoteTime = stored.updatedAt?.toUtc();
        final remoteWonConflict =
            remoteTime != null &&
            remoteTime.isAfter(local.updatedAt.toUtc()) &&
            (stored.locator != local.locator ||
                stored.progress != local.progress);

        if (remoteWonConflict) {
          await writeLocalPlace(
            item.relPath,
            LocalReadingPlace(
              locator: stored.locator,
              progress: stored.progress,
              updatedAt: remoteTime,
              deviceId: '',
              deviceName: stored.deviceName,
              pendingSync: false,
            ),
            serial: serial,
            scope: scope,
          );
          outcomes[item.bookKey] =
              BookOfflineSyncItemOutcome.adoptedRemoteConflict;
        } else {
          await writeLocalPlace(
            item.relPath,
            local.copyWith(
              locator: stored.locator.isNotEmpty
                  ? stored.locator
                  : local.locator,
              progress: stored.locator.isNotEmpty
                  ? stored.progress
                  : local.progress,
              updatedAt: remoteTime ?? local.updatedAt.toUtc(),
              pendingSync: false,
            ),
            serial: serial,
            scope: scope,
          );
          outcomes[item.bookKey] = BookOfflineSyncItemOutcome.pushedLocal;
        }
      } catch (e) {
        if (isBookNotFound(e)) {
          await deleteLocalPlace(item.relPath, serial: serial, scope: scope);
          await onBookRemovedOnServer?.call(item.relPath, serial: serial);
          outcomes[item.bookKey] = BookOfflineSyncItemOutcome.removedOnServer;
        } else if (isConnectionError(e)) {
          offline = true;
          outcomes[item.bookKey] = BookOfflineSyncItemOutcome.deferredOffline;
        } else {
          outcomes[item.bookKey] = BookOfflineSyncItemOutcome.failed;
        }
      }
    }

    return BookOfflineSyncReport(outcomes: Map.unmodifiable(outcomes));
  }
}
