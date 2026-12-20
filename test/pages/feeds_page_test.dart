import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/feed_state_controller.dart';
import 'package:quark/controllers/feeds_controller.dart';
import 'package:quark/models/feed.dart';
import 'package:quark/models/group.dart';
import 'package:quark/pages/feeds_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/feed_offline_cache.dart';
import 'package:quark/services/feeds_service.dart';
import 'package:quark/widgets/feeds/feed_opml_import_dialog.dart';
import 'package:quark/widgets/feeds/feed_proxied_image.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/secure_storage.dart';
import '../support/tap_target_guidelines.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final samplePng = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
  );

  setUpAll(mockSecureStorage);

  late StreamController<FileEvent> events;
  late StreamController<void> connections;
  late DateTime currentNow;
  late String scope;
  late List<FeedSubscription> serverFeeds;
  late List<FeedEntry> serverEntries;
  Object? refreshError;
  late List<(int, String)> fetchedImages;
  late List<int> syncedFeedIds;
  late List<({int? feedId, String? folder})> markAllCalls;
  late List<({int entryId, bool? read, bool? starred})> stateCalls;
  late List<Uri> openedLinks;
  late List<({Uint8List bytes, String fileName})> savedFiles;
  late List<int?> dismissedFeedNotifications;
  late List<List<int>> addGroupCalls;
  late List<({int id, FeedNotifyMode? notifyMode, List<int>? groupIds})>
  updateCalls;
  Uint8List? opmlExportBytes;
  PickedOpmlFile? pickedOpmlFile;
  OpmlPreviewResult? opmlPreviewResult;
  OpmlImportResult? opmlImportResult;

  FeedStateController buildState() => FeedStateController(
    listFeeds: () async {
      if (refreshError != null) throw refreshError!;
      return List<FeedSubscription>.from(serverFeeds);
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
          var items = serverEntries;
          if (feedId != null) {
            items = items.where((e) => e.feedId == feedId).toList();
          }
          if (unreadOnly) {
            items = items.where((e) => !e.read).toList();
          }
          if (starredOnly) {
            items = items.where((e) => e.starred).toList();
          }
          return FeedEntryListResult(
            entries: items,
            total: items.length,
            limit: limit ?? 100,
            offset: offset ?? 0,
          );
        },
    updateEntryState: (entryId, {read, starred}) async {
      if (refreshError != null) throw refreshError!;
      stateCalls.add((entryId: entryId, read: read, starred: starred));
      final idx = serverEntries.indexWhere((e) => e.id == entryId);
      final existing = serverEntries[idx];
      final nextRead = read ?? existing.read;
      final nextStarred = starred ?? existing.starred;
      serverEntries[idx] = existing.copyWith(
        read: nextRead,
        readAt: nextRead ? currentNow : null,
        clearReadAt: !nextRead,
        starred: nextStarred,
      );
      return FeedEntryState(
        entryId: entryId,
        feedId: existing.feedId,
        read: nextRead,
        readAt: nextRead ? currentNow : null,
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
      markAllCalls.add((feedId: feedId, folder: folder));
      final matchingFeedIds = <int>{};
      for (var i = 0; i < serverFeeds.length; i++) {
        final feed = serverFeeds[i];
        final matches =
            (feedId == null && folder == null) ||
            (feedId != null && feed.id == feedId) ||
            (folder != null && feed.folder == folder);
        if (matches) {
          matchingFeedIds.add(feed.id);
          serverFeeds[i] = feed.copyWith(unreadCount: 0);
        }
      }
      var count = 0;
      for (var i = 0; i < serverEntries.length; i++) {
        final e = serverEntries[i];
        if (!e.read && matchingFeedIds.contains(e.feedId)) {
          serverEntries[i] = e.copyWith(read: true, readAt: currentNow);
          count++;
        }
      }
      return count;
    },
    scope: () => scope,
    events: events.stream,
    connections: connections.stream,
    now: () => currentNow,
  );

  FeedsController buildController({FeedOfflineCache? cache}) {
    final resolvedCache = cache ?? FeedOfflineCache(scope: () => scope);
    return FeedsController(
      stateController: buildState(),
      offlineCache: resolvedCache,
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
                  title: 'Engineering Blog RSS',
                  type: 'application/rss+xml',
                ),
                FeedCandidate(
                  url: 'https://multi.example/atom.xml',
                  title: 'Releases Atom',
                  type: 'application/atom+xml',
                ),
              ]);
            }
            final created = FeedSubscription(
              id: 50,
              url: url,
              name: name,
              title: 'New Picked Feed',
              folder: folder,
              unreadCount: 1,
              published: groupIds.isNotEmpty,
              groups: [for (final id in groupIds) groupFor(id)],
            );
            serverFeeds = [...serverFeeds, created];
            return created;
          },
      updateFeed: (id, {name, folder, notifyMode, groupIds}) async {
        updateCalls.add((id: id, notifyMode: notifyMode, groupIds: groupIds));
        final idx = serverFeeds.indexWhere((f) => f.id == id);
        final updated = serverFeeds[idx].copyWith(
          name: name,
          folder: folder,
          notifyMode: notifyMode,
          published: groupIds?.isNotEmpty,
          groups: groupIds == null
              ? null
              : [for (final g in groupIds) groupFor(g)],
        );
        serverFeeds[idx] = updated;
        return updated;
      },
      dismissNotifications: ({feedId}) async {
        dismissedFeedNotifications.add(feedId);
      },
      deleteFeed: (id) async {
        serverFeeds = serverFeeds.where((f) => f.id != id).toList();
        serverEntries = serverEntries.where((e) => e.feedId != id).toList();
      },
      hideFeed: (id) async {
        serverFeeds = [
          for (final f in serverFeeds)
            f.id == id ? f.copyWith(hidden: true, unreadCount: 0) : f,
        ];
      },
      showFeed: (id) async {
        serverFeeds = [
          for (final f in serverFeeds)
            f.id == id ? f.copyWith(hidden: false) : f,
        ];
      },
      syncAllFeeds: () async => FeedSyncRunSummary(
        startedAt: currentNow,
        finishedAt: currentNow,
        feedsPolled: serverFeeds.length,
      ),
      syncFeed: (id) async {
        syncedFeedIds.add(id);
        final idx = serverFeeds.indexWhere((f) => f.id == id);
        if (idx >= 0) {
          final existing = serverFeeds[idx];
          serverFeeds[idx] = FeedSubscription(
            id: existing.id,
            url: existing.url,
            title: existing.title,
            name: existing.name,
            siteLink: existing.siteLink,
            icon: existing.icon,
            folder: existing.folder,
            unreadCount: existing.unreadCount,
            failing: false,
            consecutiveFailures: 0,
            lastError: '',
          );
        }
        return FeedSyncSummary(feedId: id);
      },
      fetchEntryImage: (entryId, key) async {
        fetchedImages.add((entryId, key));
        return samplePng;
      },
      exportOpml: () async =>
          opmlExportBytes ?? Uint8List.fromList(utf8.encode('<opml/>')),
      previewOpmlImport: (bytes) async =>
          opmlPreviewResult ?? const OpmlPreviewResult(),
      importOpml: (bytes) async {
        final res = opmlImportResult ?? const OpmlImportResult();
        if (res.added > 0) {
          serverFeeds = [
            ...serverFeeds,
            for (final item in res.items)
              if (item.status == OpmlImportItemStatus.added)
                FeedSubscription(
                  id: item.feedId ?? 900,
                  url: item.url,
                  title: item.title,
                  folder: item.folder,
                ),
          ];
        }
        return res;
      },
      events: events.stream,
    );
  }

  Future<void> pumpFeedsPage(
    WidgetTester tester, {
    required FeedsController controller,
    String initialLocation = AppRoutes.feeds,
    Size viewport = const Size(1280, 800),
  }) async {
    setViewport(tester, viewport);
    final router = GoRouter(
      initialLocation: initialLocation,
      routes: [
        GoRoute(
          path: AppRoutes.feeds,
          builder: (context, state) {
            final rawFeedId =
                state.uri.queryParameters[AppRoutes.feedsFeedIdParam];
            final feedId = rawFeedId == null ? null : int.tryParse(rawFeedId);
            return FeedsPage(
              controller: controller,
              initialFeedId: feedId != null && feedId > 0 ? feedId : null,
              onOpenLink: (uri) async => openedLinks.add(uri),
              onPickOpmlFile: () async => pickedOpmlFile,
              onSaveBytesToFile: (bytes, fileName) async {
                savedFiles.add((bytes: bytes, fileName: fileName));
                return '/tmp/$fileName';
              },
            );
          },
        ),
        GoRoute(
          path: AppRoutes.settings,
          builder: (context, state) => const Scaffold(body: Text('settings')),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    await AppSettings.instance.setSessionToken('token');
    await AppSettings.instance.setUsername('alice');
    AppSettings.instance.setApps(AppId.all);
    AppSettings.instance.isAdmin.value = false;

    FeedProxiedImage.clearMemoryCache();
    events = StreamController<FileEvent>.broadcast();
    connections = StreamController<void>.broadcast();
    currentNow = DateTime.utc(2026, 6, 15, 12, 0);
    scope = 'https://quark.local\u0000alice';
    refreshError = null;
    fetchedImages = [];
    syncedFeedIds = [];
    markAllCalls = [];
    stateCalls = [];
    openedLinks = [];
    savedFiles = [];
    dismissedFeedNotifications = [];
    addGroupCalls = [];
    updateCalls = [];
    opmlExportBytes = null;
    pickedOpmlFile = null;
    opmlPreviewResult = null;
    opmlImportResult = null;

    serverFeeds = [
      const FeedSubscription(
        id: 1,
        url: 'https://news.example/rss.xml',
        title: 'Daily News',
        folder: 'News',
        unreadCount: 1,
      ),
      const FeedSubscription(
        id: 2,
        url: 'https://eng.example/feed.xml',
        title: 'Quark Dev Blog',
        folder: 'Engineering',
        unreadCount: 2,
        failing: true,
        consecutiveFailures: 3,
        lastError: 'upstream returned HTTP 502',
      ),
      const FeedSubscription(
        id: 3,
        url: 'https://indie.example/atom.xml',
        title: 'Indie Notes',
        unreadCount: 1,
      ),
    ];
    serverEntries = [
      FeedEntry(
        id: 101,
        feedId: 1,
        guid: 'g101',
        url: 'https://news.example/post-101',
        title: 'World Brief',
        author: 'Pat',
        publishedAt: DateTime.utc(2026, 6, 15, 9, 0),
        fetchedAt: DateTime.utc(2026, 6, 15, 9, 5),
        content: '<p>Morning news brief.</p>',
        read: false,
      ),
      FeedEntry(
        id: 201,
        feedId: 2,
        guid: 'g201',
        url: 'https://eng.example/post-201',
        title: 'Kernel Sync Notes',
        author: 'Ada',
        publishedAt: DateTime.utc(2026, 6, 15, 11, 30),
        fetchedAt: DateTime.utc(2026, 6, 15, 11, 35),
        content:
            '<p>Details with <img data-quark-image="img1" alt="Kernel chart">.</p>',
        read: false,
      ),
      FeedEntry(
        id: 202,
        feedId: 2,
        guid: 'g202',
        url: 'https://eng.example/post-202',
        title: 'Earlier Engineering Post',
        author: 'Ada',
        publishedAt: DateTime.utc(2026, 6, 14, 15, 0),
        fetchedAt: DateTime.utc(2026, 6, 14, 15, 5),
        content: '<p>Earlier engineering body.</p>',
        read: false,
        starred: true,
      ),
      FeedEntry(
        id: 301,
        feedId: 3,
        guid: 'g301',
        url: 'https://indie.example/post-301',
        title: 'Indie Issue 1',
        publishedAt: DateTime.utc(2026, 6, 13, 10, 0),
        fetchedAt: DateTime.utc(2026, 6, 13, 10, 5),
        content: '<p>Indie essay body.</p>',
        read: false,
      ),
    ];
  });

  tearDown(() async {
    FeedProxiedImage.clearMemoryCache();
    await events.close();
    await connections.close();
  });

  testWidgets(
    'wide layout shows library folders, unread badges, failing-feed callout + retry, mark-as-read on open, proxied images & block toggle, open original, and passes tap guidelines',
    (tester) async {
      final controller = buildController();
      addTearDown(controller.dispose);

      await pumpFeedsPage(tester, controller: controller);

      // Alphabetical folder order: Engineering precedes News.
      final engTop = tester
          .getTopLeft(find.byKey(const ValueKey('feed_folder_Engineering')))
          .dy;
      final newsTop = tester
          .getTopLeft(find.byKey(const ValueKey('feed_folder_News')))
          .dy;
      expect(engTop, lessThan(newsTop));

      // All Unread badge + per-folder/per-feed unread badges.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('feed_smart_all_unread_count')),
          matching: find.text('4'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('feed_folder_unread_Engineering')),
          matching: find.text('2'),
        ),
        findsOneWidget,
      );

      // Failing feed badge + banner with failure count, error, and Retry sync.
      expect(
        find.byKey(const ValueKey('feed_failing_badge_2')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('feeds_failing_banner')),
        findsOneWidget,
      );
      expect(find.text('Sync failing (3×)'), findsOneWidget);
      expect(find.text('upstream returned HTTP 502'), findsOneWidget);

      await expectTapTargetGuidelines(tester);

      // Retry sync clears failing feed state.
      await tester.tap(find.byKey(const ValueKey('feeds_failing_retry')));
      await tester.pumpAndSettle();
      expect(syncedFeedIds, [2]);
      expect(find.byKey(const ValueKey('feeds_failing_banner')), findsNothing);

      // Open newest unread entry (201) -> automatically marked read and loads proxied image.
      await tester.tap(find.byKey(const ValueKey('feed_entry_201')));
      await tester.pumpAndSettle();

      expect(stateCalls.any((c) => c.entryId == 201 && c.read == true), isTrue);
      expect(fetchedImages, [(201, 'img1')]);
      expect(
        find.byKey(const ValueKey('feed_image_201_img1_rendered')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('feed_smart_all_unread_count')),
          matching: find.text('3'),
        ),
        findsOneWidget,
      );

      // Open original button launches external URL.
      await tester.tap(
        find.byKey(const ValueKey('feed_article_open_original')),
      );
      await tester.pumpAndSettle();
      expect(openedLinks, [Uri.parse('https://eng.example/post-201')]);

      // Toggle per-feed remote image policy to block -> shows blocked placeholder.
      await tester.tap(
        find.byKey(const ValueKey('feed_article_toggle_images')),
      );
      await tester.pumpAndSettle();
      expect(controller.imagePolicyForFeed(2), FeedImagePolicy.block);
      expect(
        find.byKey(const ValueKey('feed_image_201_img1_blocked')),
        findsOneWidget,
      );
      expect(find.text('Remote images blocked for this feed'), findsOneWidget);
    },
  );

  testWidgets('mark-all-read works per folder, per feed, and for All Unread', (
    tester,
  ) async {
    final controller = buildController();
    addTearDown(controller.dispose);

    await pumpFeedsPage(tester, controller: controller);

    // Mark Engineering folder read via folder menu.
    await tester.tap(
      find.byKey(const ValueKey('feed_folder_menu_Engineering')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('feed_folder_mark_read_Engineering')),
    );
    await tester.pumpAndSettle();
    expect(markAllCalls.last, (feedId: null, folder: 'Engineering'));
    expect(controller.totalUnreadCount, 2);

    // Mark News feed read via feed menu.
    await tester.tap(find.byKey(const ValueKey('feed_menu_1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('feed_menu_mark_read_1')));
    await tester.pumpAndSettle();
    expect(markAllCalls.last, (feedId: 1, folder: null));
    expect(controller.totalUnreadCount, 1);

    // Mark remaining All Unread via entry list Mark all read button.
    await tester.tap(find.byKey(const ValueKey('feeds_mark_all_read')));
    await tester.pumpAndSettle();
    expect(markAllCalls.last, (feedId: null, folder: null));
    expect(controller.totalUnreadCount, 0);
  });

  testWidgets(
    'hydrates cached articles when Quark is unreachable and queues offline state edits',
    (tester) async {
      final cache = FeedOfflineCache(scope: () => scope);
      await cache.saveCache(feeds: serverFeeds, entries: serverEntries);
      refreshError = http.ClientException('Connection refused');

      final controller = buildController(cache: cache);
      addTearDown(controller.dispose);

      await pumpFeedsPage(tester, controller: controller);

      expect(
        find.byKey(const ValueKey('feeds_offline_banner')),
        findsOneWidget,
      );
      expect(find.text('Offline — showing cached articles'), findsOneWidget);
      expect(find.byKey(const ValueKey('feed_entry_201')), findsOneWidget);

      // Star an article offline -> UI updates and durable queue grows.
      await tester.tap(
        find.byKey(const ValueKey('feed_entry_toggle_star_101')),
      );
      await tester.pumpAndSettle();
      expect(controller.pendingOperationsCount, 1);
      expect(find.textContaining('1 queued change'), findsOneWidget);
    },
  );

  testWidgets(
    'subscribe dialog resolves 409 candidates; edit dialog renames/moves; unsubscribe removes feed',
    (tester) async {
      final controller = buildController();
      addTearDown(controller.dispose);

      await pumpFeedsPage(tester, controller: controller);

      // Open Subscribe dialog -> submit https://multi.example -> 409 candidate picker -> pick RSS.
      await tester.tap(find.byKey(const ValueKey('feeds_subscribe')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('feed_subscribe_url')),
        'https://multi.example',
      );
      await tester.tap(find.byKey(const ValueKey('feed_subscribe_submit')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('feed_subscribe_candidates')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('feed_candidate_0')));
      await tester.pumpAndSettle();
      expect(controller.feedById(50), isNotNull);

      // Rename & move feed 50 into News.
      await tester.tap(find.byKey(const ValueKey('feed_menu_50')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('feed_menu_edit_50')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('feed_edit_name')),
        'Renamed Picked Feed',
      );
      await tester.tap(find.byKey(const ValueKey('feed_edit_save')));
      await tester.pumpAndSettle();
      expect(controller.feedById(50)?.name, 'Renamed Picked Feed');

      // Unsubscribe feed 50 with confirmation.
      await tester.tap(find.byKey(const ValueKey('feed_menu_50')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('feed_menu_unsubscribe_50')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('feed_unsubscribe_confirm')));
      await tester.pumpAndSettle();
      expect(controller.feedById(50), isNull);
    },
  );

  testWidgets(
    'narrow 360x640 layout drills down Library -> Entry List -> Article and navigates back cleanly with 48dp targets',
    (tester) async {
      final controller = buildController();
      addTearDown(controller.dispose);

      await pumpFeedsPage(
        tester,
        controller: controller,
        viewport: const Size(360, 640),
      );

      // Starts on Library pane.
      expect(
        find.byKey(const ValueKey('feed_smart_all_unread')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('feed_entry_201')), findsNothing);
      await expectTapTargetGuidelines(tester);

      // Drill down into Entry List.
      await tester.tap(find.byKey(const ValueKey('feed_smart_all_unread')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('feed_entry_201')), findsOneWidget);
      expect(find.byKey(const ValueKey('feed_smart_all_unread')), findsNothing);
      await expectTapTargetGuidelines(tester);

      // Drill down into Article View.
      await tester.tap(find.byKey(const ValueKey('feed_entry_201')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('feed_article_title')), findsOneWidget);
      expect(find.byKey(const ValueKey('feeds_article_back')), findsOneWidget);
      await expectTapTargetGuidelines(tester);

      // Back to Entry List (entry 201 was marked read on open, so unread item 101 stays visible).
      await tester.tap(find.byKey(const ValueKey('feeds_article_back')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('feed_entry_101')), findsOneWidget);
      expect(find.byKey(const ValueKey('feed_entry_201')), findsNothing);

      // Back to Library.
      await tester.tap(find.byKey(const ValueKey('feeds_entries_back')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('feed_smart_all_unread')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'exports subscriptions as quark-feeds.opml and imports OPML via preview and library refresh',
    (tester) async {
      opmlExportBytes = Uint8List.fromList(
        utf8.encode(
          '<opml version="2.0"><head><title>Quark</title></head><body/></opml>',
        ),
      );
      pickedOpmlFile = (
        name: 'reader-export.opml',
        bytes: Uint8List.fromList(
          utf8.encode('<opml version="2.0"><body/></opml>'),
        ),
      );
      opmlPreviewResult = const OpmlPreviewResult(
        total: 3,
        toAdd: 1,
        duplicates: 1,
        failed: 1,
        items: [
          OpmlImportItem(
            title: 'Rust Blog',
            url: 'https://blog.rust-lang.org/feed.xml',
            folder: 'Systems',
            status: OpmlImportItemStatus.add,
          ),
          OpmlImportItem(
            title: 'Daily News',
            url: 'https://news.example/rss.xml',
            folder: 'News',
            status: OpmlImportItemStatus.duplicate,
            reason: 'already subscribed',
          ),
          OpmlImportItem(
            title: 'Private Feed',
            url: 'http://10.0.0.1/feed.xml',
            folder: '',
            status: OpmlImportItemStatus.failed,
            reason: 'that address is not allowed',
          ),
        ],
      );
      opmlImportResult = const OpmlImportResult(
        total: 3,
        added: 1,
        duplicates: 1,
        failed: 1,
        items: [
          OpmlImportItem(
            title: 'Rust Blog',
            url: 'https://blog.rust-lang.org/feed.xml',
            folder: 'Systems',
            status: OpmlImportItemStatus.added,
            feedId: 77,
          ),
          OpmlImportItem(
            title: 'Daily News',
            url: 'https://news.example/rss.xml',
            folder: 'News',
            status: OpmlImportItemStatus.duplicate,
            reason: 'already subscribed',
          ),
          OpmlImportItem(
            title: 'Private Feed',
            url: 'http://10.0.0.1/feed.xml',
            folder: '',
            status: OpmlImportItemStatus.failed,
            reason: 'that address is not allowed',
          ),
        ],
      );

      final controller = buildController();
      addTearDown(controller.dispose);
      await pumpFeedsPage(tester, controller: controller);

      // Export OPML from Subscriptions menu.
      await tester.tap(find.byKey(const ValueKey('feeds_opml_menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('feeds_export_opml')));
      await tester.pumpAndSettle();

      expect(savedFiles, hasLength(1));
      expect(savedFiles.single.fileName, 'quark-feeds.opml');
      expect(utf8.decode(savedFiles.single.bytes), contains('<opml'));
      expect(find.text('Exported quark-feeds.opml'), findsOneWidget);

      // Import OPML from Subscriptions menu -> pick -> preview -> commit -> done.
      await tester.tap(find.byKey(const ValueKey('feeds_opml_menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('feeds_import_opml')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('feed_opml_pick_file')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('feed_opml_preview_summary')),
        findsOneWidget,
      );
      expect(find.text('Will add: 1'), findsOneWidget);
      expect(find.text('Duplicates (skipped): 1'), findsOneWidget);
      expect(find.text('Invalid / failed: 1'), findsOneWidget);
      expect(find.text('Rust Blog'), findsOneWidget);
      expect(find.text('that address is not allowed'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('feed_opml_confirm')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('feed_opml_result_summary')),
        findsOneWidget,
      );
      expect(find.text('Added: 1'), findsOneWidget);
      expect(find.text('Duplicates skipped: 1'), findsOneWidget);
      expect(find.text('Failed: 1'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('feed_opml_done')));
      await tester.pumpAndSettle();

      // Newly imported subscription appears in the refreshed library sidebar.
      expect(controller.feedById(77)?.folder, 'Systems');
      expect(find.byKey(const ValueKey('feed_folder_Systems')), findsOneWidget);
      expect(find.byKey(const ValueKey('feed_row_77')), findsOneWidget);
    },
  );

  testWidgets(
    'honors ?feedId= deep link, dismisses feed notifications, edits notifyMode, and shows dedupe anomaly banner',
    (tester) async {
      serverFeeds = [
        const FeedSubscription(
          id: 1,
          url: 'https://news.example/rss.xml',
          title: 'Daily News',
          folder: 'News',
          unreadCount: 1,
          dedupeAnomaly: true,
        ),
        const FeedSubscription(
          id: 2,
          url: 'https://tech.example/atom.xml',
          title: 'Tech Weekly',
          unreadCount: 2,
        ),
      ];
      final controller = buildController();
      addTearDown(controller.dispose);
      await pumpFeedsPage(
        tester,
        controller: controller,
        initialLocation: AppRoutes.feedsRoute(feedId: 1),
      );

      expect(controller.selection, const FeedSelection.feed(1));
      expect(dismissedFeedNotifications, [1]);
      expect(
        find.byKey(const ValueKey('feed_dedupe_anomaly_1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('feeds_dedupe_anomaly_banner')),
        findsOneWidget,
      );
      expect(
        find.text(
          'Feed regenerated item IDs — notifications were suppressed for that sync.',
        ),
        findsOneWidget,
      );

      // Open row menu -> Notifications: Off -> choose All new articles -> Save.
      await tester.tap(find.byKey(const ValueKey('feed_menu_1')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('feed_menu_notifications_1')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('feed_menu_notifications_1')));
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(const ValueKey('feed_edit_notify_all')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('feed_edit_notify_all')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('feed_edit_save')));
      await tester.pumpAndSettle();

      expect(controller.feedById(1)?.notifyMode, FeedNotifyMode.all);
      expect(find.byKey(const ValueKey('feed_notify_badge_1')), findsOneWidget);
    },
  );

  group('Published feeds (#5175)', () {
    const publishedFeed = FeedSubscription(
      id: 7,
      url: '',
      title: 'Town Hall',
      folder: 'News',
      unreadCount: 1,
      published: true,
    );

    const personalMenuKeys = [
      'feed_menu_sync_',
      'feed_menu_edit_',
      'feed_menu_notifications_',
      'feed_menu_unsubscribe_',
    ];

    Future<void> openMenu(WidgetTester tester, int id) async {
      await tester.ensureVisible(find.byKey(ValueKey('feed_menu_$id')));
      await tester.tap(find.byKey(ValueKey('feed_menu_$id')));
      await tester.pumpAndSettle();
    }

    Future<void> closeMenu(WidgetTester tester) async {
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
    }

    void expectKeys(List<String> prefixes, int id, Matcher matcher) {
      for (final prefix in prefixes) {
        expect(find.byKey(ValueKey('$prefix$id')), matcher, reason: prefix);
      }
    }

    for (final viewport in const [Size(360, 640), Size(1280, 800)]) {
      testWidgets(
        'a non-admin sees the badge, a reduced menu, and hides and shows it at $viewport',
        (tester) async {
          serverFeeds = [...serverFeeds, publishedFeed];
          final controller = buildController();
          addTearDown(controller.dispose);
          await pumpFeedsPage(
            tester,
            controller: controller,
            viewport: viewport,
          );

          expect(
            find.byKey(const ValueKey('feed_published_badge_7')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('feed_published_badge_1')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey('feed_hidden_section')),
            findsNothing,
          );

          await openMenu(tester, 7);
          expectKeys(
            const [
              'feed_menu_mark_read_',
              'feed_menu_image_policy_',
              'feed_menu_hide_',
            ],
            7,
            findsOneWidget,
          );
          expectKeys(
            const [
              ...personalMenuKeys,
              'feed_menu_remove_',
              'feed_menu_publish_',
            ],
            7,
            findsNothing,
          );
          await tester.tap(find.byKey(const ValueKey('feed_menu_hide_7')));
          await tester.pumpAndSettle();

          expect(find.byKey(const ValueKey('feed_row_7')), findsNothing);
          expect(
            find.byKey(const ValueKey('feed_hidden_section')),
            findsOneWidget,
          );
          // Collapsed until opened.
          expect(find.byKey(const ValueKey('feed_show_7')), findsNothing);
          await tester.ensureVisible(
            find.byKey(const ValueKey('feed_hidden_section')),
          );
          await tester.tap(find.byKey(const ValueKey('feed_hidden_section')));
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.byKey(const ValueKey('feed_show_7')));
          await tester.tap(find.byKey(const ValueKey('feed_show_7')));
          await tester.pumpAndSettle();

          expect(find.byKey(const ValueKey('feed_row_7')), findsOneWidget);
          expect(
            find.byKey(const ValueKey('feed_hidden_section')),
            findsNothing,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets('a non-admin gets no publish option or group picker', (
      tester,
    ) async {
      final controller = buildController();
      addTearDown(controller.dispose);
      await pumpFeedsPage(tester, controller: controller);

      await openMenu(tester, 1);
      expect(find.byKey(const ValueKey('feed_menu_publish_1')), findsNothing);
      expectKeys(personalMenuKeys, 1, findsOneWidget);
      await closeMenu(tester);

      await tester.tap(find.byKey(const ValueKey('feeds_subscribe')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('feed_publish_groups_help')),
        findsNothing,
      );
    });

    testWidgets(
      'an admin edits a published feed without notification options and removes it',
      (tester) async {
        AppSettings.instance.isAdmin.value = true;
        serverFeeds = [...serverFeeds, publishedFeed];
        final controller = buildController();
        addTearDown(controller.dispose);
        await pumpFeedsPage(tester, controller: controller);

        await openMenu(tester, 7);
        expectKeys(
          const [
            'feed_menu_sync_',
            'feed_menu_mark_read_',
            'feed_menu_edit_',
            'feed_menu_image_policy_',
            'feed_menu_hide_',
            'feed_menu_publish_',
            'feed_menu_remove_',
          ],
          7,
          findsOneWidget,
        );
        expectKeys(
          const ['feed_menu_notifications_', 'feed_menu_unsubscribe_'],
          7,
          findsNothing,
        );

        await tester.tap(find.byKey(const ValueKey('feed_menu_edit_7')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('feed_edit_notify_off')),
          findsNothing,
        );
        await tester.enterText(
          find.byKey(const ValueKey('feed_edit_name')),
          'Town Hall News',
        );
        await tester.tap(find.byKey(const ValueKey('feed_edit_save')));
        await tester.pumpAndSettle();
        expect(updateCalls.last, (id: 7, notifyMode: null, groupIds: null));
        expect(controller.feedById(7)?.name, 'Town Hall News');

        await openMenu(tester, 7);
        await tester.tap(find.byKey(const ValueKey('feed_menu_remove_7')));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('everyone it is published to'),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('feed_remove_confirm')));
        await tester.pumpAndSettle();
        expect(controller.feedById(7), isNull);
      },
    );

    testWidgets(
      'an admin publishes a personal feed to groups, unpublishes it, and subscribes for a group',
      (tester) async {
        AppSettings.instance.isAdmin.value = true;
        final controller = buildController();
        addTearDown(controller.dispose);
        await pumpFeedsPage(tester, controller: controller);

        await openMenu(tester, 3);
        expectKeys(personalMenuKeys, 3, findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('feed_menu_publish_3')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('feed_publish_groups_help')),
          findsOneWidget,
        );
        // Everyone is offered first.
        expect(
          tester
              .getTopLeft(
                find.byKey(const ValueKey('principal_option_group_1')),
              )
              .dy,
          lessThan(
            tester
                .getTopLeft(
                  find.byKey(const ValueKey('principal_option_group_4')),
                )
                .dy,
          ),
        );
        await tester.tap(
          find.byKey(const ValueKey('principal_option_group_4')),
        );
        await tester.pumpAndSettle();
        // A feed going to groups notifies nobody.
        expect(
          find.byKey(const ValueKey('feed_edit_notify_off')),
          findsNothing,
        );
        await tester.tap(find.byKey(const ValueKey('feed_edit_save')));
        await tester.pumpAndSettle();
        expect(updateCalls.last.id, 3);
        expect(updateCalls.last.notifyMode, isNull);
        expect(updateCalls.last.groupIds, [4]);
        expect(
          find.byKey(const ValueKey('feed_published_badge_3')),
          findsOneWidget,
        );

        await openMenu(tester, 3);
        await tester.tap(find.byKey(const ValueKey('feed_menu_publish_3')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('principal_option_group_4')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('feed_edit_save')));
        await tester.pumpAndSettle();
        expect(updateCalls.last.groupIds, isEmpty);
        expect(
          find.byKey(const ValueKey('feed_published_badge_3')),
          findsNothing,
        );

        await tester.tap(find.byKey(const ValueKey('feeds_subscribe')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('feed_subscribe_url')),
          'https://everyone.example/rss.xml',
        );
        await tester.tap(
          find.byKey(const ValueKey('principal_option_group_1')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('feed_subscribe_submit')));
        await tester.pumpAndSettle();
        expect(addGroupCalls, [
          [1],
        ]);
      },
    );
  });
}

/// The published group [id] stands for in the fakes: 1 is everyone, 4 family.
FeedPublishedGroup groupFor(int id) =>
    FeedPublishedGroup(id: id, name: id == 1 ? 'everyone' : 'family');
