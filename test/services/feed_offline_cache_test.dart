import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/feed.dart';
import 'package:quark/services/feed_offline_cache.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late String currentScope;
  late FeedOfflineCache cache;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    currentScope = 'https://quark-a.local\u0000alice';
    cache = FeedOfflineCache(
      scope: () => currentScope,
      now: () => DateTime.utc(2026, 6, 15, 12, 0),
    );
  });

  test(
    'persists feeds, entries, and image policies strictly per host + username',
    () async {
      final feed = FeedSubscription(
        id: 7,
        url: 'https://feeds.example/rss.xml',
        title: 'Example',
        name: 'Daily',
        folder: 'Tech',
        unreadCount: 1,
        failing: true,
        consecutiveFailures: 6,
        lastError: 'timeout',
      );
      final entry = FeedEntry(
        id: 101,
        feedId: 7,
        guid: 'g-101',
        url: 'https://feeds.example/101',
        title: 'Offline Ready',
        author: 'Alice',
        publishedAt: DateTime.utc(2026, 6, 15, 10, 0),
        fetchedAt: DateTime.utc(2026, 6, 15, 10, 5),
        content: '<p>Hello <img data-quark-image="k1" alt="Pic"></p>',
        read: false,
        starred: true,
        images: const [FeedEntryImage(imageKey: 'k1')],
      );

      await cache.saveCache(feeds: [feed], entries: [entry]);
      await cache.setImagePolicy(7, FeedImagePolicy.block);

      final loaded = await cache.loadCache();
      expect(loaded, isNotNull);
      expect(loaded!.feeds.single.id, 7);
      expect(loaded.feeds.single.failing, isTrue);
      expect(loaded.feeds.single.consecutiveFailures, 6);
      expect(loaded.feeds.single.lastError, 'timeout');
      expect(loaded.entries.single.id, 101);
      expect(loaded.entries.single.starred, isTrue);
      expect(loaded.entries.single.images.single.imageKey, 'k1');
      expect(await cache.loadImagePolicies(), {7: FeedImagePolicy.block});

      // Different user on same host cannot read Alice's cache or policy.
      currentScope = 'https://quark-a.local\u0000bob';
      expect(await cache.loadCache(), isNull);
      expect(await cache.loadImagePolicies(), isEmpty);

      // Same user on different host cannot read Alice's cache or policy either.
      currentScope = 'https://quark-b.local\u0000alice';
      expect(await cache.loadCache(), isNull);
      expect(await cache.loadImagePolicies(), isEmpty);

      // Switching back restores Alice's cache; reverting policy to proxy clears key.
      currentScope = 'https://quark-a.local\u0000alice';
      await cache.setImagePolicy(7, FeedImagePolicy.proxy);
      expect(await cache.loadImagePolicies(), isEmpty);

      await cache.clearCache();
      expect(await cache.loadCache(), isNull);
    },
  );

  test(
    'caps cached entries while preserving starred and newest items',
    () async {
      final base = DateTime.utc(2026, 1, 1);
      final entries = [
        FeedEntry(
          id: 1,
          feedId: 1,
          guid: 'oldest-starred',
          fetchedAt: base,
          publishedAt: base,
          starred: true,
        ),
        for (var i = 2; i <= FeedOfflineCache.maxCachedEntries + 25; i++)
          FeedEntry(
            id: i,
            feedId: 1,
            guid: 'g-$i',
            fetchedAt: base.add(Duration(minutes: i)),
            publishedAt: base.add(Duration(minutes: i)),
          ),
      ];

      await cache.saveCache(feeds: const [], entries: entries);
      final loaded = await cache.loadCache();
      expect(loaded, isNotNull);
      expect(loaded!.entries, hasLength(FeedOfflineCache.maxCachedEntries));
      expect(loaded.entries.any((e) => e.id == 1), isTrue);
      expect(loaded.entries.first.id, FeedOfflineCache.maxCachedEntries + 25);
      expect(loaded.entries.any((e) => e.id == 2), isFalse);
    },
  );

  test('round-trips published, groups and hidden (#5175)', () async {
    await cache.saveCache(
      feeds: const [
        FeedSubscription(id: 4, url: '', published: true, hidden: true),
        FeedSubscription(
          id: 5,
          url: 'https://feeds.example/town.xml',
          published: true,
          groups: [FeedPublishedGroup(id: 1, name: 'everyone')],
        ),
      ],
      entries: const [],
    );
    final loaded = await cache.loadCache();
    expect(loaded!.feeds.map((f) => (f.published, f.hidden, f.groups.length)), [
      (true, true, 0),
      (true, false, 1),
    ]);
  });

  test('loads a snapshot saved before published feeds existed', () async {
    SharedPreferences.setMockInitialValues({
      FeedOfflineCache.cacheKeyForScope(currentScope):
          '{"feeds":[{"id":7,"url":"https://feeds.example/rss.xml",'
          '"title":"Example","unreadCount":2}],"entries":[],'
          '"savedAt":"2026-06-15T12:00:00Z"}',
    });
    final loaded = await cache.loadCache();
    final feed = loaded!.feeds.single;
    expect(feed.id, 7);
    expect(feed.unreadCount, 2);
    expect(feed.published, isFalse);
    expect(feed.groups, isEmpty);
    expect(feed.hidden, isFalse);
  });

  test('ignores corrupt persisted cache JSON gracefully', () async {
    SharedPreferences.setMockInitialValues({
      FeedOfflineCache.cacheKeyForScope(currentScope): '{not-valid-json',
      FeedOfflineCache.imagePoliciesKeyForScope(currentScope): '{bad',
    });

    expect(await cache.loadCache(), isNull);
    expect(await cache.loadImagePolicies(), isEmpty);
  });
}
