import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/models/feed.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/feeds_service.dart';
import 'package:quark/utils/error_text.dart';

const _feedJson = {
  'id': 7,
  'url': 'https://feeds.example/rss.xml',
  'title': 'Example',
  'name': 'Daily',
  'siteLink': 'https://feeds.example/',
  'icon': '',
  'folder': 'News',
  'etag': '',
  'lastModified': '',
  'lastFetchedAt': null,
  'nextFetchAt': null,
  'lastError': '',
  'consecutiveFailures': 0,
  'failing': false,
  'unreadCount': 4,
  'createdAt': '2026-06-15T00:00:00Z',
  'updatedAt': '2026-06-15T00:00:00Z',
};

const _entryJson = {
  'id': 11,
  'feedId': 7,
  'guid': 'e-11',
  'url': 'https://feeds.example/11',
  'title': 'Post 11',
  'author': 'Bob',
  'publishedAt': '2026-06-15T08:00:00Z',
  'fetchedAt': '2026-06-15T09:00:00Z',
  'content': '<p>Body</p>',
  'read': false,
  'readAt': null,
  'starred': true,
  'images': [
    {'imageKey': 'img-1'},
  ],
};

const _stateJson = {
  'entryId': 11,
  'feedId': 7,
  'read': true,
  'readAt': '2026-06-15T10:00:00Z',
  'starred': true,
  'updatedAt': '2026-06-15T10:00:00Z',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<http.Request> requests;

  void mockRespond(int status, [Object? body]) {
    resetSharedHttpClient();
    sharedHttpClientFactory = () => MockClient((request) async {
      requests.add(request);
      return http.Response(body == null ? '' : jsonEncode(body), status);
    });
  }

  setUp(() {
    requests = [];
  });

  tearDown(() {
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
  });

  test('lists, gets, adds, updates, deletes, and syncs feeds', () async {
    mockRespond(200, [_feedJson]);
    final feeds = await FeedsService.listFeeds();
    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '$apiBasePath/feeds');
    expect(feeds.single.unreadCount, 4);

    mockRespond(201, _feedJson);
    final created = await FeedsService.addFeed(
      url: 'https://feeds.example/rss.xml',
      name: 'Daily',
      folder: 'News',
    );
    expect(requests.last.method, 'POST');
    expect(created.id, 7);

    mockRespond(200, _feedJson);
    final fetched = await FeedsService.getFeed(7);
    expect(requests.last.url.path, '$apiBasePath/feeds/7');
    expect(fetched.unreadCount, 4);

    mockRespond(200, _feedJson);
    await FeedsService.updateFeed(
      7,
      name: 'Updated',
      folder: '',
      notifyMode: FeedNotifyMode.all,
    );
    expect(requests.last.method, 'PATCH');
    expect(jsonDecode(requests.last.body), {
      'name': 'Updated',
      'folder': '',
      'notifyMode': 'all',
    });

    mockRespond(200, {'dismissedCount': 2});
    final dismissed = await FeedsService.dismissNotifications(feedId: 7);
    expect(requests.last.method, 'POST');
    expect(requests.last.url.path, '$apiBasePath/feeds/notifications/dismiss');
    expect(jsonDecode(requests.last.body), {'feedId': 7});
    expect(dismissed, 2);

    mockRespond(200, {'dismissedCount': 1});
    expect(await FeedsService.dismissNotifications(), 1);
    expect(jsonDecode(requests.last.body), isEmpty);

    mockRespond(204);
    await FeedsService.deleteFeed(7);
    expect(requests.last.method, 'DELETE');
    expect(requests.last.url.path, '$apiBasePath/feeds/7');

    mockRespond(200, {
      'startedAt': '2026-06-15T10:00:00Z',
      'finishedAt': '2026-06-15T10:00:01Z',
      'feedsPolled': 1,
      'notModified': 0,
      'newEntries': 2,
      'failures': 0,
      'feeds': [
        {
          'feedId': 7,
          'newEntries': 2,
          'firstSync': false,
          'notModified': false,
          'failed': false,
          'failing': false,
        },
      ],
    });
    final run = await FeedsService.syncAllFeeds();
    expect(requests.last.url.path, '$apiBasePath/feeds/sync');
    expect(run.newEntries, 2);

    mockRespond(200, {
      'feedId': 7,
      'newEntries': 1,
      'firstSync': false,
      'notModified': false,
      'failed': false,
      'failing': false,
    });
    final oneSync = await FeedsService.syncFeed(7);
    expect(requests.last.url.path, '$apiBasePath/feeds/7/sync');
    expect(oneSync.newEntries, 1);
  });

  test('publishes to groups, regroups, hides and shows (#5175)', () async {
    mockRespond(201, {
      ..._feedJson,
      'published': true,
      'groups': [
        {'id': 1, 'name': 'everyone'},
      ],
    });
    final published = await FeedsService.addFeed(
      url: 'https://feeds.example/rss.xml',
      groupIds: const [1, 4],
    );
    expect(requests.last.method, 'POST');
    expect(jsonDecode(requests.last.body), {
      'url': 'https://feeds.example/rss.xml',
      'name': '',
      'folder': '',
      'discover': false,
      'groupIds': [1, 4],
    });
    expect(published.published, isTrue);
    expect(published.groups.single.name, 'everyone');

    mockRespond(200, {..._feedJson, 'published': true});
    await FeedsService.updateFeed(7, groupIds: const [4]);
    expect(requests.last.method, 'PATCH');
    expect(requests.last.url.path, '$apiBasePath/feeds/7');
    expect(jsonDecode(requests.last.body), {
      'groupIds': [4],
    });

    mockRespond(200, _feedJson);
    final unpublished = await FeedsService.updateFeed(7, groupIds: const []);
    expect(jsonDecode(requests.last.body), {'groupIds': <int>[]});
    expect(unpublished.published, isFalse);

    mockRespond(204);
    await FeedsService.hideFeed(7);
    expect(requests.last.method, 'PUT');
    expect(requests.last.url.path, '$apiBasePath/feeds/7/hidden');

    mockRespond(204);
    await FeedsService.showFeed(7);
    expect(requests.last.method, 'DELETE');
    expect(requests.last.url.path, '$apiBasePath/feeds/7/hidden');
  });

  test(
    'a personal subscribe or edit leaves groupIds out of the body',
    () async {
      mockRespond(201, _feedJson);
      await FeedsService.addFeed(url: 'https://feeds.example/rss.xml');
      expect(
        (jsonDecode(requests.last.body) as Map).containsKey('groupIds'),
        isFalse,
      );
      mockRespond(200, _feedJson);
      await FeedsService.updateFeed(7, name: 'Mine');
      expect(jsonDecode(requests.last.body), {'name': 'Mine'});
    },
  );

  test('surfaces the 409 for an address already published and a 403', () async {
    mockRespond(409, {
      'error': 'that feed is already published; add groups to it instead',
    });
    Object? caught;
    try {
      await FeedsService.addFeed(
        url: 'https://x.example/',
        groupIds: const [1],
      );
    } catch (e) {
      caught = e;
    }
    expect(
      Errors.message(caught!, 'subscribe to feed'),
      contains('already published'),
    );

    mockRespond(403, {
      'error': 'only an admin can publish or change a published feed',
    });
    await expectLater(
      FeedsService.deleteFeed(7),
      throwsA(isA<MessageException>()),
    );
  });

  test(
    'throws FeedCandidatesException when discovery returns 409 candidates',
    () async {
      mockRespond(409, {
        'error': 'that page offers several feeds',
        'candidates': [
          {'url': 'https://feeds.example/1.xml', 'title': 'One', 'type': 'rss'},
        ],
      });

      await expectLater(
        FeedsService.addFeed(url: 'https://feeds.example', discover: true),
        throwsA(
          isA<FeedCandidatesException>().having(
            (e) => e.candidates.single.url,
            'candidate url',
            'https://feeds.example/1.xml',
          ),
        ),
      );
    },
  );

  test(
    'lists entries with filters, gets entry, updates state, reconciles, and marks read',
    () async {
      mockRespond(200, {
        'entries': [_entryJson],
        'total': 1,
        'limit': 25,
        'offset': 5,
      });
      final listResult = await FeedsService.listEntries(
        feedId: 7,
        folder: '',
        unreadOnly: true,
        starredOnly: true,
        limit: 25,
        offset: 5,
      );
      expect(requests.last.url.path, '$apiBasePath/feeds/entries');
      expect(requests.last.url.queryParameters, {
        'feedId': '7',
        'folder': '',
        'unreadOnly': 'true',
        'starredOnly': 'true',
        'limit': '25',
        'offset': '5',
      });
      expect(listResult.entries.single.images.single.imageKey, 'img-1');

      mockRespond(200, _entryJson);
      final detail = await FeedsService.getEntry(11);
      expect(requests.last.url.path, '$apiBasePath/feeds/entries/11');
      expect(detail.starred, isTrue);

      mockRespond(200, _stateJson);
      final updated = await FeedsService.updateEntryState(11, read: true);
      expect(requests.last.method, 'PATCH');
      expect(requests.last.url.path, '$apiBasePath/feeds/entries/11/state');
      expect(jsonDecode(requests.last.body), {'read': true});
      expect(updated.read, isTrue);

      mockRespond(200, {
        'changed': 1,
        'states': [_stateJson],
      });
      final reconciled = await FeedsService.reconcileEntryStates(const [
        FeedStateOp(entryId: 11, read: true, starred: false),
      ]);
      expect(requests.last.method, 'POST');
      expect(
        requests.last.url.path,
        '$apiBasePath/feeds/entries/state/reconcile',
      );
      expect(jsonDecode(requests.last.body), {
        'items': [
          {'entryId': 11, 'read': true, 'starred': false},
        ],
      });
      expect(reconciled.changed, 1);

      mockRespond(200, {'markedCount': 42});
      final before = DateTime.utc(2026, 6, 15, 10, 0);
      final marked = await FeedsService.markAllRead(
        feedId: 7,
        folder: 'News',
        before: before,
      );
      expect(requests.last.method, 'POST');
      expect(requests.last.url.path, '$apiBasePath/feeds/mark-read');
      expect(jsonDecode(requests.last.body), {
        'feedId': 7,
        'folder': 'News',
        'before': '2026-06-15T10:00:00.000Z',
      });
      expect(marked, 42);
    },
  );

  test(
    'maps 4xx server errors to MessageException and 5xx to ApiException',
    () async {
      mockRespond(404, {'error': 'feed entry not found'});
      await expectLater(
        FeedsService.getEntry(999),
        throwsA(isA<MessageException>()),
      );

      mockRespond(500, {'error': 'internal failure'});
      await expectLater(
        FeedsService.listFeeds(),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 500),
        ),
      );
    },
  );

  test(
    'builds entryImageUrl and fetches entry image bytes with auth headers',
    () async {
      final url = FeedsService.entryImageUrl(11, 'img-key/1');
      expect(url.path, '$apiBasePath/feeds/entries/11/images/img-key%2F1');

      resetSharedHttpClient();
      sharedHttpClientFactory = () => MockClient((request) async {
        requests.add(request);
        return http.Response.bytes(
          [0x89, 0x50, 0x4E, 0x47],
          200,
          headers: const {'content-type': 'image/png'},
        );
      });

      final bytes = await FeedsService.fetchEntryImage(11, 'img-1');
      expect(requests.last.method, 'GET');
      expect(
        requests.last.url.path,
        '$apiBasePath/feeds/entries/11/images/img-1',
      );
      expect(bytes, [0x89, 0x50, 0x4E, 0x47]);

      mockRespond(404, {'error': 'feed image not found'});
      await expectLater(
        FeedsService.fetchEntryImage(11, 'missing'),
        throwsA(isA<MessageException>()),
      );
    },
  );

  test(
    'exports OPML bytes, previews OPML import, imports OPML, and maps errors',
    () async {
      const sampleXml = '<opml version="2.0"><body/></opml>';
      resetSharedHttpClient();
      sharedHttpClientFactory = () => MockClient((request) async {
        requests.add(request);
        return http.Response.bytes(
          utf8.encode(sampleXml),
          200,
          headers: const {'content-type': 'text/x-opml; charset=utf-8'},
        );
      });

      final exported = await FeedsService.exportOpml();
      expect(requests.last.method, 'GET');
      expect(requests.last.url.path, '$apiBasePath/feeds/opml');
      expect(utf8.decode(exported), sampleXml);

      mockRespond(200, {
        'total': 2,
        'toAdd': 1,
        'duplicates': 1,
        'failed': 0,
        'items': [
          {
            'title': 'Alpha',
            'url': 'https://feeds.example/alpha.xml',
            'folder': 'Tech',
            'status': 'add',
          },
          {
            'title': 'Existing',
            'url': 'https://feeds.example/existing.xml',
            'folder': '',
            'status': 'duplicate',
            'reason': 'already subscribed',
          },
        ],
      });
      final preview = await FeedsService.previewOpmlImport(
        utf8.encode(sampleXml),
      );
      expect(requests.last.method, 'POST');
      expect(requests.last.url.path, '$apiBasePath/feeds/opml/preview');
      expect(requests.last.headers['Content-Type'], startsWith('text/x-opml'));
      expect(preview.toAdd, 1);
      expect(preview.duplicates, 1);

      mockRespond(200, {
        'total': 2,
        'added': 1,
        'duplicates': 0,
        'failed': 1,
        'items': [
          {
            'title': 'Alpha',
            'url': 'https://feeds.example/alpha.xml',
            'folder': 'Tech',
            'status': 'added',
            'feedId': 42,
          },
          {
            'title': 'Bad',
            'url': 'http://127.0.0.1/feed.xml',
            'folder': '',
            'status': 'failed',
            'reason': 'that address is not allowed',
          },
        ],
      });
      final imported = await FeedsService.importOpml(utf8.encode(sampleXml));
      expect(requests.last.method, 'POST');
      expect(requests.last.url.path, '$apiBasePath/feeds/opml/import');
      expect(imported.added, 1);
      expect(imported.failed, 1);
      expect(imported.items.first.feedId, 42);

      mockRespond(400, {'error': 'the file is not a valid OPML document'});
      await expectLater(
        FeedsService.previewOpmlImport(utf8.encode('bad')),
        throwsA(isA<MessageException>()),
      );
    },
  );
}
