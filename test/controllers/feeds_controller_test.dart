import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/controllers/feed_state_controller.dart';
import 'package:quark/controllers/feeds_controller.dart';
import 'package:quark/models/feed.dart';
import 'package:quark/models/group.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/feed_offline_cache.dart';
import 'package:quark/services/feeds_service.dart';
import 'package:quark_widgets/quark_widgets.dart' show PrincipalKind;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late StreamController<FileEvent> events;
  late StreamController<void> connections;
  late DateTime currentNow;
  late String currentScope;
  late List<FeedSubscription> serverFeeds;
  late List<FeedEntry> serverEntries;
  Object? refreshError;
  Object? updateError;
  Object? markAllError;
  late int syncAllCalls;
  late List<int> syncFeedCalls;
  late List<({int? feedId, String? folder, DateTime? before})> markAllCalls;
  late int refreshCount;
  late List<
    ({
      int id,
      String? name,
      String? folder,
      FeedNotifyMode? notifyMode,
      List<int>? groupIds,
    })
  >
  updateCalls;
  late List<List<int>> addGroupCalls;
  late List<int> hideCalls;
  late List<int> showCalls;
  late List<int?> dismissCalls;
  Uint8List? exportedOpmlBytes;
  OpmlPreviewResult? previewResult;
  OpmlImportResult? importResult;

  FeedStateController buildState() => FeedStateController(
    listFeeds: () async {
      refreshCount++;
      if (refreshError != null) throw refreshError!;
      return serverFeeds;
    },
    listEntries:
        ({
          feedId,
          folder,
          unreadOnly = false,
          starredOnly = false,
          limit,
          offset,
        }) async {
          if (refreshError != null) throw refreshError!;
          final hiddenIds = {
            for (final f in serverFeeds)
              if (f.hidden) f.id,
          };
          final visible = serverEntries
              .where((e) => !hiddenIds.contains(e.feedId))
              .toList();
          return FeedEntryListResult(
            entries: visible,
            total: visible.length,
            limit: limit ?? 50,
            offset: offset ?? 0,
          );
        },
    updateEntryState: (id, {read, starred}) async {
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
    reconcileEntryStates: (items) async => FeedReconcileResult(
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
    ),
    markAllRead: ({feedId, folder, before}) async {
      markAllCalls.add((feedId: feedId, folder: folder, before: before));
      if (markAllError != null) throw markAllError!;
      return 1;
    },
    scope: () => currentScope,
    events: events.stream,
    connections: connections.stream,
    now: () => currentNow,
  );

  FeedsController buildController(
    FeedStateController state,
    FeedOfflineCache cache, {
    bool admin = false,
  }) => FeedsController(
    stateController: state,
    offlineCache: cache,
    isAdmin: () => admin,
    listGroups: () async => const [
      Group(id: 1, name: 'everyone', builtin: true),
      Group(id: 4, name: 'family'),
    ],
    addFeed:
        ({
          required url,
          name = '',
          folder = '',
          discover = false,
          groupIds = const [],
        }) async {
          addGroupCalls.add(groupIds);
          if (discover && url == 'https://multi.example') {
            throw const FeedCandidatesException([
              FeedCandidate(
                url: 'https://multi.example/rss.xml',
                title: 'Main RSS',
              ),
              FeedCandidate(
                url: 'https://multi.example/atom.xml',
                title: 'Atom Feed',
              ),
            ]);
          }
          final created = FeedSubscription(
            id: 99,
            url: url,
            name: name,
            title: 'Added Feed',
            folder: folder,
            published: groupIds.isNotEmpty,
          );
          serverFeeds = [...serverFeeds, created];
          return created;
        },
    updateFeed: (id, {name, folder, notifyMode, groupIds}) async {
      updateCalls.add((
        id: id,
        name: name,
        folder: folder,
        notifyMode: notifyMode,
        groupIds: groupIds,
      ));
      final idx = serverFeeds.indexWhere((f) => f.id == id);
      final updated = serverFeeds[idx].copyWith(
        name: name,
        folder: folder,
        notifyMode: notifyMode,
        published: groupIds?.isNotEmpty,
      );
      serverFeeds[idx] = updated;
      return updated;
    },
    dismissNotifications: ({feedId}) async {
      dismissCalls.add(feedId);
    },
    deleteFeed: (id) async {
      serverFeeds = serverFeeds.where((f) => f.id != id).toList();
      serverEntries = serverEntries.where((e) => e.feedId != id).toList();
    },
    hideFeed: (id) async {
      hideCalls.add(id);
      serverFeeds = [
        for (final f in serverFeeds)
          f.id == id ? f.copyWith(hidden: true, unreadCount: 0) : f,
      ];
    },
    showFeed: (id) async {
      showCalls.add(id);
      serverFeeds = [
        for (final f in serverFeeds)
          f.id == id ? f.copyWith(hidden: false, unreadCount: 1) : f,
      ];
    },
    syncAllFeeds: () async {
      syncAllCalls++;
      return FeedSyncRunSummary(
        startedAt: currentNow,
        finishedAt: currentNow,
        feedsPolled: serverFeeds.length,
      );
    },
    syncFeed: (id) async {
      syncFeedCalls.add(id);
      return FeedSyncSummary(feedId: id);
    },
    fetchEntryImage: (entryId, key) async => Uint8List.fromList([1, 2, 3]),
    exportOpml: () async =>
        exportedOpmlBytes ?? Uint8List.fromList(utf8.encode('<opml/>')),
    previewOpmlImport: (bytes) async =>
        previewResult ?? const OpmlPreviewResult(),
    importOpml: (bytes) async {
      final res = importResult ?? const OpmlImportResult();
      if (res.added > 0) {
        serverFeeds = [
          ...serverFeeds,
          const FeedSubscription(
            id: 200,
            url: 'https://imported.example/rss.xml',
            title: 'Imported Feed',
            folder: 'Imported',
          ),
        ];
      }
      return res;
    },
    events: events.stream,
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    events = StreamController<FileEvent>.broadcast();
    connections = StreamController<void>.broadcast();
    currentNow = DateTime.utc(2026, 6, 15, 10, 0);
    currentScope = 'https://quark-a.local\u0000alice';
    refreshError = null;
    updateError = null;
    markAllError = null;
    syncAllCalls = 0;
    syncFeedCalls = [];
    markAllCalls = [];
    updateCalls = [];
    addGroupCalls = [];
    hideCalls = [];
    showCalls = [];
    dismissCalls = [];
    refreshCount = 0;
    exportedOpmlBytes = null;
    previewResult = null;
    importResult = null;

    serverFeeds = [
      const FeedSubscription(
        id: 1,
        url: 'https://feeds.example/b.xml',
        title: 'Beta Blog',
        folder: 'Zebra',
        unreadCount: 1,
      ),
      const FeedSubscription(
        id: 2,
        url: 'https://feeds.example/a.xml',
        title: 'Alpha News',
        folder: 'Engineering',
        unreadCount: 2,
        failing: true,
        consecutiveFailures: 5,
        lastError: 'HTTP 502 Bad Gateway',
      ),
      const FeedSubscription(
        id: 3,
        url: 'https://feeds.example/u.xml',
        title: 'Unfiled Feed',
        unreadCount: 0,
      ),
    ];
    serverEntries = [
      FeedEntry(
        id: 10,
        feedId: 1,
        guid: 'g10',
        title: 'Old Zebra',
        publishedAt: DateTime.utc(2026, 6, 10, 10, 0),
        fetchedAt: DateTime.utc(2026, 6, 10, 10, 0),
        content: '<p>Old body</p>',
        read: false,
      ),
      FeedEntry(
        id: 20,
        feedId: 2,
        guid: 'g20',
        title: 'Newest Eng',
        publishedAt: DateTime.utc(2026, 6, 12, 10, 0),
        fetchedAt: DateTime.utc(2026, 6, 12, 10, 0),
        content: '<p>Eng body</p>',
        read: false,
        starred: true,
      ),
      FeedEntry(
        id: 21,
        feedId: 2,
        guid: 'g21',
        title: 'Middle Eng',
        publishedAt: DateTime.utc(2026, 6, 11, 10, 0),
        fetchedAt: DateTime.utc(2026, 6, 11, 10, 0),
        content: '<p>Middle body</p>',
        read: false,
      ),
    ];
  });

  tearDown(() async {
    await events.close();
    await connections.close();
  });

  test(
    'groups folders alphabetically, sorts entries newest-first, and marks read on open',
    () async {
      final state = buildState();
      final cache = FeedOfflineCache(scope: () => currentScope);
      final controller = buildController(state, cache);

      await controller.refresh();

      expect(controller.folders.map((f) => f.name), ['Engineering', 'Zebra']);
      expect(controller.folders.first.unreadCount, 2);
      expect(controller.folders.first.hasFailing, isTrue);
      expect(controller.unfiledFeeds.map((f) => f.id), [3]);
      expect(controller.totalUnreadCount, 3);
      expect(controller.visibleEntries.map((e) => e.id), [20, 21, 10]);

      // Opening an unread entry selects it, keeps it visible in reader, and marks it read.
      await controller.openEntry(controller.visibleEntries.first);
      expect(controller.selectedEntry?.id, 20);
      expect(controller.selectedEntry?.read, isTrue);
      expect(controller.totalUnreadCount, 2);
      expect(controller.visibleEntries.map((e) => e.id), [21, 10]);

      // Folder selection exposes failing feed banner & folder mark-all-read.
      controller.selectLibrary(const FeedSelection.folder('Engineering'));
      expect(controller.failingFeedsInSelection.single.id, 2);
      await controller.markCurrentScopeRead();
      expect(markAllCalls.last.folder, 'Engineering');
      expect(controller.folders.first.unreadCount, 0);

      controller.dispose();
      state.dispose();
    },
  );

  test(
    'hydrates from offline cache when Quark is unreachable and queues offline toggles',
    () async {
      final state1 = buildState();
      final cache1 = FeedOfflineCache(scope: () => currentScope);
      final first = buildController(state1, cache1);
      await first.refresh();
      await first.setImagePolicy(2, FeedImagePolicy.block);
      first.dispose();
      state1.dispose();

      // Restart while offline.
      refreshError = http.ClientException('offline');
      updateError = http.ClientException('offline');
      final state2 = buildState();
      final cache2 = FeedOfflineCache(scope: () => currentScope);
      final offline = buildController(state2, cache2);

      await offline.refresh();
      expect(offline.isOffline, isTrue);
      expect(offline.error, isNull);
      expect(offline.feeds, hasLength(3));
      expect(offline.visibleEntries.map((e) => e.id), [20, 21, 10]);
      expect(offline.imagePolicyForFeed(2), FeedImagePolicy.block);

      // Opening an entry offline marks it read locally and queues for sync.
      await offline.openEntry(offline.visibleEntries.first);
      expect(offline.selectedEntry?.read, isTrue);
      expect(offline.pendingOperationsCount, 1);

      offline.dispose();
      state2.dispose();
    },
  );

  test(
    'handles multi-candidate 409 subscribe, sync, rename/move, and live SSE reload',
    () async {
      final state = buildState();
      final cache = FeedOfflineCache(scope: () => currentScope);
      final controller = buildController(state, cache);
      await controller.refresh();

      await expectLater(
        controller.subscribe(url: 'https://multi.example', discover: true),
        throwsA(isA<FeedCandidatesException>()),
      );

      final added = await controller.subscribe(
        url: 'https://multi.example/rss.xml',
        name: 'Picked',
        folder: 'Tech',
        discover: false,
      );
      expect(added.id, 99);
      expect(syncFeedCalls, [99]);
      expect(controller.selection, const FeedSelection.feed(99));

      await controller.syncAll();
      expect(syncAllCalls, 1);

      await controller.renameOrMoveFeed(99, name: 'Renamed', folder: '');
      expect(controller.feedById(99)?.name, 'Renamed');

      events.add(const FileEvent(kind: 'feed_synced', path: ''));
      await pumpEventQueue();
      expect(controller.feeds.any((f) => f.id == 99), isTrue);

      await controller.unsubscribeFeed(99);
      expect(controller.feedById(99), isNull);
      expect(controller.selection, const FeedSelection.allUnread());

      controller.dispose();
      state.dispose();
    },
  );

  test(
    'exports OPML, previews OPML without refreshing, and refreshes only when import adds feeds',
    () async {
      final state = buildState();
      final cache = FeedOfflineCache(scope: () => currentScope);
      final controller = buildController(state, cache);
      await controller.refresh();
      final initialRefreshes = refreshCount;

      exportedOpmlBytes = Uint8List.fromList(
        utf8.encode('<opml version="2.0"><body/></opml>'),
      );
      final bytes = await controller.exportSubscriptionsOpml();
      expect(utf8.decode(bytes), '<opml version="2.0"><body/></opml>');
      expect(controller.isExportingOpml, isFalse);

      previewResult = const OpmlPreviewResult(
        total: 1,
        toAdd: 1,
        items: [
          OpmlImportItem(
            title: 'Imported Feed',
            url: 'https://imported.example/rss.xml',
            folder: 'Imported',
            status: OpmlImportItemStatus.add,
          ),
        ],
      );
      final prev = await controller.previewOpml(bytes);
      expect(prev.toAdd, 1);
      expect(refreshCount, initialRefreshes);

      importResult = const OpmlImportResult(total: 1, duplicates: 1);
      final zeroAdded = await controller.importOpmlSubscriptions(bytes);
      expect(zeroAdded.added, 0);
      expect(refreshCount, initialRefreshes);

      importResult = const OpmlImportResult(
        total: 1,
        added: 1,
        items: [
          OpmlImportItem(
            title: 'Imported Feed',
            url: 'https://imported.example/rss.xml',
            folder: 'Imported',
            status: OpmlImportItemStatus.added,
            feedId: 200,
          ),
        ],
      );
      final addedRes = await controller.importOpmlSubscriptions(bytes);
      expect(addedRes.added, 1);
      expect(refreshCount, initialRefreshes + 1);
      expect(controller.feedById(200)?.folder, 'Imported');

      controller.dispose();
      state.dispose();
    },
  );

  test(
    'updates per-feed notifyMode, computes anomaly feeds, and applies route feedId',
    () async {
      serverFeeds = [
        serverFeeds[0],
        serverFeeds[1].copyWith(dedupeAnomaly: true),
        serverFeeds[2],
      ];
      final state = buildState();
      final cache = FeedOfflineCache(scope: () => currentScope);
      final controller = buildController(state, cache);
      await controller.refresh();

      await controller.setFeedNotifyMode(1, FeedNotifyMode.digest);
      expect(controller.feedById(1)?.notifyMode, FeedNotifyMode.digest);
      expect(updateCalls.last.notifyMode, FeedNotifyMode.digest);

      expect(controller.dedupeAnomalyFeedsInSelection.map((f) => f.id), [2]);

      controller.applyRouteFeedId(2);
      await pumpEventQueue();
      expect(controller.selection, const FeedSelection.feed(2));
      expect(controller.entryFilter, FeedEntryFilter.all);
      expect(dismissCalls, [2]);
      expect(controller.dedupeAnomalyFeedsInSelection.map((f) => f.id), [2]);

      controller.applyRouteFeedId(null);
      await pumpEventQueue();
      expect(controller.selection, const FeedSelection.allUnread());
      expect(dismissCalls, [2, null]);

      controller.dispose();
      state.dispose();
    },
  );

  group('Published feeds (#5175)', () {
    setUp(() {
      serverFeeds = [
        ...serverFeeds,
        const FeedSubscription(
          id: 4,
          url: '',
          title: 'Town Hall',
          folder: 'Zebra',
          unreadCount: 1,
          published: true,
        ),
        const FeedSubscription(
          id: 5,
          url: '',
          title: 'Hidden Bulletin',
          folder: 'Bulletins',
          published: true,
          hidden: true,
          failing: true,
        ),
      ];
      serverEntries = [
        ...serverEntries,
        FeedEntry(
          id: 40,
          feedId: 4,
          guid: 'g40',
          title: 'Town news',
          publishedAt: DateTime.utc(2026, 6, 9, 10, 0),
          fetchedAt: DateTime.utc(2026, 6, 9, 10, 0),
          read: false,
        ),
      ];
    });

    test(
      'hidden feeds stay out of folders, counts and views and are listed as hidden',
      () async {
        final state = buildState();
        final cache = FeedOfflineCache(scope: () => currentScope);
        final controller = buildController(state, cache);
        await controller.refresh();

        expect(controller.folders.map((f) => f.name), ['Engineering', 'Zebra']);
        expect(
          controller.folders.last.feeds.map((f) => f.id),
          containsAll([1, 4]),
        );
        expect(controller.hiddenFeeds.map((f) => f.id), [5]);
        expect(controller.failingFeedsInSelection.map((f) => f.id), [2]);
        expect(controller.existingFolders, isNot(contains('Bulletins')));
        expect(controller.totalUnreadCount, 4);

        await controller.hideFeed(4);
        expect(hideCalls, [4]);
        expect(controller.hiddenFeeds.map((f) => f.id), [5, 4]);
        expect(
          controller.folders.last.feeds.map((f) => f.id),
          isNot(contains(4)),
        );
        expect(controller.totalUnreadCount, 3);
        expect(controller.visibleEntries.any((e) => e.feedId == 4), isFalse);

        await controller.showFeed(5);
        expect(showCalls, [5]);
        expect(controller.hiddenFeeds.map((f) => f.id), [4]);
        expect(controller.folders.map((f) => f.name), contains('Bulletins'));

        controller.dispose();
        state.dispose();
      },
    );

    test('hiding the selected feed returns to All Unread', () async {
      final state = buildState();
      final cache = FeedOfflineCache(scope: () => currentScope);
      final controller = buildController(state, cache);
      await controller.refresh();

      controller.selectLibrary(const FeedSelection.feed(4));
      await controller.hideFeed(4);
      expect(controller.selection, const FeedSelection.allUnread());

      controller.dispose();
      state.dispose();
    });

    test(
      'exposes the admin flag and groups, publishes, regroups, unpublishes and removes',
      () async {
        final state = buildState();
        final cache = FeedOfflineCache(scope: () => currentScope);
        final controller = buildController(state, cache, admin: true);
        await controller.refresh();
        expect(controller.isAdmin, isTrue);
        expect(
          (await controller.publishGroups()).map(
            (g) => (g.kind, g.id, g.name, g.isBuiltin),
          ),
          [
            (PrincipalKind.group, 1, 'everyone', true),
            (PrincipalKind.group, 4, 'family', false),
          ],
        );

        await controller.renameOrMoveFeed(
          3,
          name: '',
          folder: '',
          groupIds: const [1, 4],
        );
        expect(updateCalls.last.id, 3);
        expect(updateCalls.last.groupIds, [1, 4]);
        expect(updateCalls.last.notifyMode, isNull);
        expect(controller.feedById(3)?.published, isTrue);

        await controller.renameOrMoveFeed(
          3,
          name: '',
          folder: '',
          groupIds: const [],
        );
        expect(updateCalls.last.groupIds, isEmpty);
        expect(controller.feedById(3)?.published, isFalse);

        await controller.subscribe(
          url: 'https://everyone.example/rss.xml',
          discover: false,
          groupIds: const [1],
        );
        expect(addGroupCalls.last, [1]);
        expect(controller.feedById(99)?.published, isTrue);

        await controller.unsubscribeFeed(4);
        expect(controller.feedById(4), isNull);

        controller.dispose();
        state.dispose();
      },
    );

    test('a non-admin is not an admin and subscribes personally', () async {
      final state = buildState();
      final cache = FeedOfflineCache(scope: () => currentScope);
      final controller = buildController(state, cache);
      await controller.refresh();
      expect(controller.isAdmin, isFalse);
      await controller.subscribe(url: 'https://mine.example/rss.xml');
      expect(addGroupCalls.last, isEmpty);

      controller.dispose();
      state.dispose();
    });

    test(
      'a feed_changed event for a published feed reloads the library',
      () async {
        final state = buildState();
        final cache = FeedOfflineCache(scope: () => currentScope);
        final controller = buildController(state, cache);
        await controller.refresh();

        serverFeeds = [
          ...serverFeeds.where((f) => f.id != 4),
          const FeedSubscription(
            id: 6,
            url: '',
            title: 'Newly Published',
            published: true,
          ),
        ];
        events.add(
          const FileEvent(kind: 'feed_changed', path: '', data: {'feedId': 6}),
        );
        await pumpEventQueue();
        expect(controller.feedById(6)?.published, isTrue);
        expect(controller.feedById(4), isNull);

        controller.dispose();
        state.dispose();
      },
    );
  });
}
