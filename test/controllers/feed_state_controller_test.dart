import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/controllers/feed_state_controller.dart';
import 'package:quark/models/feed.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late StreamController<FileEvent> events;
  late StreamController<void> connections;
  late DateTime currentNow;
  late String currentScope;
  late List<FeedSubscription> serverFeeds;
  late List<FeedEntry> serverEntries;
  late List<({int id, bool? read, bool? starred})> updateCalls;
  late List<List<FeedStateOp>> reconcileCalls;
  late List<({int? feedId, String? folder, DateTime? before})> markAllCalls;
  Object? updateError;
  Object? reconcileError;
  Object? markAllError;
  FeedReconcileResult Function(List<FeedStateOp>)? customReconcile;
  Future<int> Function({int? feedId, String? folder, DateTime? before})?
  customMarkAll;

  FeedStateController buildController() => FeedStateController(
    listFeeds: () async => serverFeeds,
    listEntries:
        ({
          feedId,
          folder,
          unreadOnly = false,
          starredOnly = false,
          limit,
          offset,
        }) async {
          final filtered = serverEntries
              .where((e) => feedId == null || e.feedId == feedId)
              .toList(growable: false);
          return FeedEntryListResult(
            entries: filtered,
            total: filtered.length,
            limit: limit ?? 50,
            offset: offset ?? 0,
          );
        },
    updateEntryState: (id, {read, starred}) async {
      updateCalls.add((id: id, read: read, starred: starred));
      if (updateError != null) throw updateError!;
      final idx = serverEntries.indexWhere((e) => e.id == id);
      final existing = serverEntries[idx];
      final nextRead = read ?? existing.read;
      final nextStarred = starred ?? existing.starred;
      serverEntries[idx] = existing.copyWith(
        read: nextRead,
        readAt: nextRead ? (existing.readAt ?? currentNow) : null,
        clearReadAt: !nextRead,
        starred: nextStarred,
      );
      return FeedEntryState(
        entryId: id,
        feedId: existing.feedId,
        read: nextRead,
        readAt: serverEntries[idx].readAt,
        starred: nextStarred,
        updatedAt: currentNow,
      );
    },
    reconcileEntryStates: (items) async {
      reconcileCalls.add(items);
      if (reconcileError != null) throw reconcileError!;
      if (customReconcile != null) return customReconcile!(items);
      return FeedReconcileResult(
        changed: items.length,
        states: [
          for (final item in items)
            FeedEntryState(
              entryId: item.entryId,
              feedId: serverEntries
                  .firstWhere((e) => e.id == item.entryId)
                  .feedId,
              read: item.read ?? false,
              readAt: item.read == true ? currentNow : null,
              starred: item.starred ?? false,
              updatedAt: currentNow,
            ),
        ],
      );
    },
    markAllRead: ({feedId, folder, before}) async {
      markAllCalls.add((feedId: feedId, folder: folder, before: before));
      if (markAllError != null) throw markAllError!;
      if (customMarkAll != null) {
        return customMarkAll!(feedId: feedId, folder: folder, before: before);
      }
      return 1;
    },
    scope: () => currentScope,
    events: events.stream,
    connections: connections.stream,
    now: () => currentNow,
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    events = StreamController<FileEvent>.broadcast();
    connections = StreamController<void>.broadcast();
    currentNow = DateTime.utc(2026, 6, 15, 10, 0);
    currentScope = 'https://quark-a.local\u0000alice';
    updateCalls = [];
    reconcileCalls = [];
    markAllCalls = [];
    updateError = null;
    reconcileError = null;
    markAllError = null;
    customReconcile = null;
    customMarkAll = null;

    serverFeeds = [
      const FeedSubscription(
        id: 1,
        url: 'https://feeds.example/tech.xml',
        name: 'Tech',
        folder: 'Tech',
        unreadCount: 2,
      ),
      const FeedSubscription(
        id: 2,
        url: 'https://feeds.example/news.xml',
        name: 'News',
        folder: 'News',
        unreadCount: 1,
      ),
    ];
    serverEntries = [
      FeedEntry(
        id: 101,
        feedId: 1,
        guid: 'g-101',
        title: 'Older Tech',
        publishedAt: DateTime.utc(2026, 6, 10, 10, 0),
        fetchedAt: DateTime.utc(2026, 6, 10, 10, 0),
        read: false,
        starred: false,
      ),
      FeedEntry(
        id: 102,
        feedId: 1,
        guid: 'g-102',
        title: 'Newer Tech',
        publishedAt: DateTime.utc(2026, 6, 12, 10, 0),
        fetchedAt: DateTime.utc(2026, 6, 12, 10, 0),
        read: false,
        starred: false,
      ),
      FeedEntry(
        id: 201,
        feedId: 2,
        guid: 'g-201',
        title: 'News Item',
        publishedAt: DateTime.utc(2026, 6, 11, 10, 0),
        fetchedAt: DateTime.utc(2026, 6, 11, 10, 0),
        read: false,
        starred: false,
      ),
    ];
  });

  tearDown(() async {
    await events.close();
    await connections.close();
  });

  test(
    'applies optimistic updates and rolls back on permanent 4xx errors',
    () async {
      final controller = buildController();
      await controller.refresh();
      expect(controller.unreadCountOf(1), 2);
      expect(controller.totalUnreadCount, 3);

      var notifications = 0;
      controller.addListener(() => notifications++);

      // Optimistic read/star online.
      await controller.setRead(101, true);
      expect(controller.entryById(101)!.read, isTrue);
      expect(controller.unreadCountOf(1), 1);
      expect(controller.feeds.first.unreadCount, 1);
      expect(controller.hasPendingOperations, isFalse);

      await controller.setStarred(101, true);
      expect(controller.entryById(101)!.starred, isTrue);
      expect(notifications, greaterThanOrEqualTo(4));

      // Permanent 404 rolls back optimistic state and rethrows.
      updateError = ApiException(404, 'entry missing');
      await expectLater(
        controller.setRead(102, true),
        throwsA(isA<ApiException>()),
      );
      expect(controller.entryById(102)!.read, isFalse);
      expect(controller.unreadCountOf(1), 1);
      expect(controller.hasPendingOperations, isFalse);

      // Permanent 400 on markAllRead rolls back too.
      markAllError = ApiException(400, 'bad filter');
      await expectLater(
        controller.markAllRead(feedId: 1),
        throwsA(isA<ApiException>()),
      );
      expect(controller.entryById(102)!.read, isFalse);
      expect(controller.unreadCountOf(1), 1);
      expect(controller.hasPendingOperations, isFalse);

      controller.dispose();
    },
  );

  test(
    'queues offline edits persistently across controller restarts and flushes on reconnect',
    () async {
      final first = buildController();
      await first.refresh();

      // Go offline (ClientException, TimeoutException, and 503).
      updateError = http.ClientException('offline');
      await first.setRead(101, true);
      updateError = TimeoutException('timed out');
      await first.setStarred(101, true);
      markAllError = ApiException(503, 'restarting');
      await first.markAllRead(feedId: 2);

      expect(first.hasPendingOperations, isTrue);
      expect(
        first.pendingStateOps[101],
        const FeedStateOp(entryId: 101, read: true, starred: true),
      );
      expect(first.pendingMarkAllReadOps, const [FeedMarkAllReadOp(feedId: 2)]);
      expect(first.unreadCountOf(1), 1);
      expect(first.unreadCountOf(2), 0);
      first.dispose();

      // Simulate app restart with a fresh controller instance reading SharedPreferences.
      final restarted = buildController();
      await restarted.ensureLoaded();
      expect(restarted.hasPendingOperations, isTrue);
      expect(
        restarted.pendingStateOps[101],
        const FeedStateOp(entryId: 101, read: true, starred: true),
      );
      expect(restarted.pendingMarkAllReadOps, const [
        FeedMarkAllReadOp(feedId: 2),
      ]);

      // Loading feeds + entries before flush keeps queued edits overlaid!
      restarted.setFeeds(serverFeeds);
      restarted.setEntries(serverEntries);
      expect(restarted.entryById(101)!.read, isTrue);
      expect(restarted.entryById(101)!.starred, isTrue);
      expect(restarted.entryById(201)!.read, isTrue);
      expect(restarted.unreadCountOf(1), 1);
      expect(restarted.unreadCountOf(2), 0);

      // Come back online and emit a connection event -> auto-flushes queued ops.
      markAllCalls.clear();
      reconcileCalls.clear();
      updateError = null;
      markAllError = null;
      connections.add(null);
      await pumpEventQueue();

      expect(reconcileCalls, hasLength(1));
      expect(reconcileCalls.single, const [
        FeedStateOp(entryId: 101, read: true, starred: true),
      ]);
      expect(markAllCalls, [(feedId: 2, folder: null, before: null)]);
      expect(restarted.hasPendingOperations, isFalse);

      // Confirm durable storage is cleared after flush.
      final afterFlush = buildController();
      await afterFlush.ensureLoaded();
      expect(afterFlush.hasPendingOperations, isFalse);

      restarted.dispose();
      afterFlush.dispose();
    },
  );

  test(
    'enforces conflict rule locally for repeated offline edits and on server reconcile',
    () async {
      final controller = buildController();
      await controller.refresh();

      // Repeated offline edits on 101: read=true followed by read=false -> read=true wins.
      // Repeated offline edits on 102: starred=true followed by starred=false -> starred=true wins.
      updateError = http.ClientException('offline');
      await controller.setRead(101, true);
      await controller.setRead(101, false);
      expect(controller.pendingStateOps[101]?.read, isTrue);
      expect(controller.entryById(101)!.read, isTrue);
      expect(controller.unreadCountOf(1), 1);

      await controller.setStarred(102, true);
      await controller.setStarred(102, false);
      expect(controller.pendingStateOps[102]?.starred, isTrue);
      expect(controller.entryById(102)!.starred, isTrue);

      // Also queue an offline unread/clear-star on 201 where server already marked read=true & starred=true on another device.
      await controller.setRead(201, false);
      await controller.setStarred(201, false);

      // Reconnect via SSE 'resync' event and reconcile against server states.
      updateError = null;
      customReconcile = (items) => FeedReconcileResult(
        changed: 2,
        states: [
          FeedEntryState(
            entryId: 101,
            feedId: 1,
            read: true,
            readAt: currentNow,
            starred: false,
            updatedAt: currentNow,
          ),
          FeedEntryState(
            entryId: 102,
            feedId: 1,
            read: false,
            starred: true,
            updatedAt: currentNow,
          ),
          FeedEntryState(
            entryId: 201,
            feedId: 2,
            read: true, // server read wins over offline read:false!
            readAt: currentNow,
            starred: true, // server starred wins over offline starred:false!
            updatedAt: currentNow,
          ),
        ],
      );

      events.add(const FileEvent(kind: 'resync', path: ''));
      await pumpEventQueue();

      expect(controller.hasPendingOperations, isFalse);
      expect(controller.entryById(101)!.read, isTrue);
      expect(controller.entryById(102)!.starred, isTrue);
      expect(controller.entryById(201)!.read, isTrue);
      expect(controller.entryById(201)!.starred, isTrue);
      expect(controller.unreadCountOf(2), 0);
      controller.dispose();
    },
  );

  test(
    'drops stale 404 markAllRead op during flush and keeps flushing later ops',
    () async {
      final controller = buildController();
      await controller.refresh();

      markAllError = http.ClientException('offline');
      await controller.markAllRead(feedId: 1);
      await controller.markAllRead(feedId: 2);
      expect(controller.pendingMarkAllReadOps, hasLength(2));

      markAllCalls.clear();
      markAllError = null;
      customMarkAll = ({feedId, folder, before}) async {
        if (feedId == 1) throw ApiException(404, 'feed deleted');
        return 1;
      };

      await controller.flushPending();
      expect(controller.hasPendingOperations, isFalse);
      expect(markAllCalls, [
        (feedId: 1, folder: null, before: null),
        (feedId: 2, folder: null, before: null),
      ]);
      controller.dispose();
    },
  );

  test(
    'updates local entries and unread counts immediately on feed_state_changed SSE events',
    () async {
      final controller = buildController();
      await controller.refresh();

      // Entry state update from another device.
      events.add(
        const FileEvent(
          kind: 'feed_state_changed',
          path: '',
          data: {
            'entries': [
              {'feedId': 1, 'entryId': 101, 'read': true, 'starred': true},
            ],
            'unreadCounts': {'1': 1},
          },
        ),
      );
      await pumpEventQueue();

      expect(controller.entryById(101)!.read, isTrue);
      expect(controller.entryById(101)!.starred, isTrue);
      expect(controller.unreadCountOf(1), 1);

      // Mark-all-read with before cutoff from another device preserves newer entry 102.
      events.add(
        const FileEvent(
          kind: 'feed_state_changed',
          path: '',
          data: {
            'markAllRead': true,
            'feedId': 2,
            'folder': 'News',
            'before': '2026-06-15T00:00:00Z',
            'markedCount': 1,
            'unreadCounts': {'2': 0},
          },
        ),
      );
      await pumpEventQueue();

      expect(controller.entryById(201)!.read, isTrue);
      expect(controller.entryById(102)!.read, isFalse);
      expect(controller.unreadCountOf(2), 0);
      expect(controller.totalUnreadCount, 1);

      controller.dispose();
    },
  );

  test('isolates offline queues and state per host and username', () async {
    final controller = buildController();
    await controller.refresh();

    // Queue offline edit for Quark A / Alice.
    updateError = http.ClientException('offline');
    await controller.setRead(101, true);
    expect(controller.hasPendingOperations, isTrue);
    expect(controller.entryById(101)!.read, isTrue);

    // Switch to Quark A / Bob: Alice's queue and entries must not leak!
    currentScope = 'https://quark-a.local\u0000bob';
    await controller.ensureLoaded();
    expect(controller.hasPendingOperations, isFalse);
    expect(controller.entries, isEmpty);

    // Queue a different offline edit for Quark A / Bob.
    await controller.setStarred(201, true);
    expect(controller.pendingStateOps.keys, [201]);

    // Switch to Quark B / Alice: must also be clean!
    currentScope = 'https://quark-b.local\u0000alice';
    await controller.ensureLoaded();
    expect(controller.hasPendingOperations, isFalse);

    // Switch back to Quark A / Alice: Alice's queued op on 101 is intact.
    currentScope = 'https://quark-a.local\u0000alice';
    await controller.ensureLoaded();
    expect(controller.pendingStateOps.keys, [101]);
    expect(controller.pendingStateOps[101]?.read, isTrue);

    // Switch back to Quark A / Bob and flush online: Bob's op flushes cleanly.
    currentScope = 'https://quark-a.local\u0000bob';
    await controller.ensureLoaded();
    updateError = null;
    await controller.flushPending();
    expect(reconcileCalls.single, const [
      FeedStateOp(entryId: 201, starred: true),
    ]);
    expect(controller.hasPendingOperations, isFalse);

    // Verify Alice's queue is STILL intact after Bob flushed!
    currentScope = 'https://quark-a.local\u0000alice';
    await controller.ensureLoaded();
    expect(controller.pendingStateOps.keys, [101]);

    controller.dispose();
  });
}
