import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/feed.dart';

/// Feed models and #3719 offline conflict-rule merging.
void main() {
  group('FeedSubscription', () {
    test('round-trips JSON and picks displayTitle', () {
      final sub = FeedSubscription.fromJson({
        'id': 12,
        'url': 'https://feeds.example/rss.xml',
        'title': 'Example Site',
        'name': 'Daily Tech',
        'siteLink': 'https://feeds.example/',
        'icon': 'https://feeds.example/favicon.ico',
        'folder': 'Tech',
        'etag': '"v2"',
        'lastModified': 'Mon, 15 Jun 2026 10:00:00 GMT',
        'lastFetchedAt': '2026-06-15T10:00:00Z',
        'nextFetchAt': '2026-06-15T11:00:00Z',
        'lastError': '',
        'consecutiveFailures': 0,
        'failing': false,
        'notifyMode': 'digest',
        'dedupeAnomaly': true,
        'unreadCount': 7,
        'createdAt': '2026-06-01T00:00:00Z',
        'updatedAt': '2026-06-15T10:00:00Z',
      });

      expect(sub.id, 12);
      expect(sub.unreadCount, 7);
      expect(sub.notifyMode, FeedNotifyMode.digest);
      expect(sub.dedupeAnomaly, isTrue);
      expect(sub.displayTitle, 'Daily Tech');

      final roundTrip = FeedSubscription.fromJson(sub.toJson());
      expect(roundTrip.id, sub.id);
      expect(roundTrip.unreadCount, 7);
      expect(roundTrip.notifyMode, FeedNotifyMode.digest);
      expect(roundTrip.dedupeAnomaly, isTrue);
      expect(roundTrip.folder, 'Tech');
      expect(
        sub
            .copyWith(
              name: '',
              unreadCount: 0,
              notifyMode: FeedNotifyMode.all,
              dedupeAnomaly: false,
            )
            .notifyMode,
        FeedNotifyMode.all,
      );
      expect(
        sub.copyWith(name: '', unreadCount: 0).displayTitle,
        'Example Site',
      );
      expect(sub.copyWith(name: '').copyWith(unreadCount: 3).unreadCount, 3);

      expect(FeedNotifyMode.fromApi('off'), FeedNotifyMode.off);
      expect(FeedNotifyMode.fromApi('all'), FeedNotifyMode.all);
      expect(FeedNotifyMode.fromApi('digest'), FeedNotifyMode.digest);
      expect(FeedNotifyMode.fromApi('unknown'), FeedNotifyMode.off);
    });

    test('round-trips published, groups and hidden (#5175)', () {
      final sub = FeedSubscription.fromJson({
        'id': 5,
        'url': '',
        'title': 'Town News',
        'published': true,
        'groups': [
          {'id': 1, 'name': 'everyone'},
          {'id': 4, 'name': 'family'},
        ],
        'hidden': true,
      });
      expect(sub.published, isTrue);
      expect(sub.hidden, isTrue);
      expect(sub.groups.map((g) => (g.id, g.name)), [
        (1, 'everyone'),
        (4, 'family'),
      ]);
      final roundTrip = FeedSubscription.fromJson(sub.toJson());
      expect(roundTrip.published, isTrue);
      expect(roundTrip.hidden, isTrue);
      expect(roundTrip.groups.map((g) => g.id), [1, 4]);
      final copied = sub.copyWith(unreadCount: 2);
      expect(
        (copied.published, copied.hidden, copied.groups.length),
        (true, true, 2),
      );
    });

    test('missing published, groups and hidden mean a personal feed', () {
      final sub = FeedSubscription.fromJson({'id': 5, 'url': 'https://x/'});
      expect(sub.published, isFalse);
      expect(sub.groups, isEmpty);
      expect(sub.hidden, isFalse);
    });

    test('displayTitle never renders empty when the address is withheld', () {
      const sub = FeedSubscription(id: 5, url: '', published: true);
      expect(sub.displayTitle, 'Untitled feed');
    });
  });

  group('FeedEntry and FeedEntryListResult', () {
    test('round-trips JSON, images, copyWith, and effectiveTimestamp', () {
      final fetched = DateTime.utc(2026, 6, 15, 10, 0);
      final published = DateTime.utc(2026, 6, 14, 9, 30);
      final readAt = DateTime.utc(2026, 6, 15, 11, 0);

      final result = FeedEntryListResult.fromJson({
        'total': 1,
        'limit': 50,
        'offset': 0,
        'entries': [
          {
            'id': 42,
            'feedId': 7,
            'guid': 'post-42',
            'url': 'https://feeds.example/42',
            'title': 'Article 42',
            'author': 'Alice',
            'publishedAt': published.toIso8601String(),
            'fetchedAt': fetched.toIso8601String(),
            'content': '<p>Hello</p>',
            'read': true,
            'readAt': readAt.toIso8601String(),
            'starred': true,
            'images': [
              {'imageKey': 'abc123'},
            ],
          },
        ],
      });

      expect(result.total, 1);
      expect(result.limit, 50);
      expect(result.offset, 0);

      final entry = result.entries.single;
      expect(entry.id, 42);
      expect(entry.read, isTrue);
      expect(entry.starred, isTrue);
      expect(entry.effectiveTimestamp, published);
      expect(entry.images, const [FeedEntryImage(imageKey: 'abc123')]);

      final roundTrip = FeedEntry.fromJson(entry.toJson());
      expect(roundTrip.id, entry.id);
      expect(roundTrip.readAt, readAt);
      expect(roundTrip.images, entry.images);

      final cleared = entry.copyWith(read: false, clearReadAt: true);
      expect(cleared.read, isFalse);
      expect(cleared.readAt, isNull);
      expect(cleared.starred, isTrue);

      final noPub = FeedEntry(id: 1, feedId: 1, guid: 'g', fetchedAt: fetched);
      expect(noPub.effectiveTimestamp, fetched);
    });
  });

  group('FeedSyncSummary, FeedEntryState, and FeedReconcileResult', () {
    test('parses sync summary, candidate, state, and reconcile result', () {
      final candidate = FeedCandidate.fromJson({
        'url': 'https://feeds.example/atom.xml',
        'title': 'Atom',
        'type': 'application/atom+xml',
      });
      expect(candidate.toJson()['type'], 'application/atom+xml');

      final run = FeedSyncRunSummary.fromJson({
        'startedAt': '2026-06-15T10:00:00Z',
        'finishedAt': '2026-06-15T10:00:02Z',
        'feedsPolled': 1,
        'notModified': 0,
        'newEntries': 3,
        'failures': 0,
        'feeds': [
          {
            'feedId': 5,
            'newEntries': 3,
            'dedupeAnomaly': true,
            'firstSync': true,
            'notModified': false,
            'failed': false,
            'failing': false,
          },
        ],
      });
      expect(run.feedsPolled, 1);
      expect(run.feeds.single.firstSync, isTrue);

      final state = FeedEntryState.fromJson({
        'entryId': 99,
        'feedId': 5,
        'read': true,
        'readAt': '2026-06-15T10:05:00Z',
        'starred': true,
        'updatedAt': '2026-06-15T10:05:00Z',
      });
      expect(FeedEntryState.fromJson(state.toJson()), state);

      final reconcile = FeedReconcileResult.fromJson({
        'changed': 1,
        'states': [state.toJson()],
      });
      expect(reconcile.changed, 1);
      expect(reconcile.states.single, state);
    });
  });

  group('FeedStateOp.merge (#3719 conflict rule)', () {
    test('read wins over unread in both directions', () {
      const readTrue = FeedStateOp(entryId: 1, read: true);
      const readFalse = FeedStateOp(entryId: 1, read: false);
      const readNull = FeedStateOp(entryId: 1);

      expect(
        readTrue.merge(readFalse),
        const FeedStateOp(entryId: 1, read: true),
      );
      expect(
        readFalse.merge(readTrue),
        const FeedStateOp(entryId: 1, read: true),
      );
      expect(
        readTrue.merge(readNull),
        const FeedStateOp(entryId: 1, read: true),
      );
      expect(
        readNull.merge(readFalse),
        const FeedStateOp(entryId: 1, read: false),
      );
      expect(
        readFalse.merge(readFalse),
        const FeedStateOp(entryId: 1, read: false),
      );
    });

    test('starred wins over unstarred in both directions', () {
      const starTrue = FeedStateOp(entryId: 2, starred: true);
      const starFalse = FeedStateOp(entryId: 2, starred: false);
      const starNull = FeedStateOp(entryId: 2);

      expect(
        starTrue.merge(starFalse),
        const FeedStateOp(entryId: 2, starred: true),
      );
      expect(
        starFalse.merge(starTrue),
        const FeedStateOp(entryId: 2, starred: true),
      );
      expect(
        starTrue.merge(starNull),
        const FeedStateOp(entryId: 2, starred: true),
      );
      expect(
        starNull.merge(starFalse),
        const FeedStateOp(entryId: 2, starred: false),
      );
    });

    test(
      'combines orthogonal read and starred fields and round-trips JSON',
      () {
        const a = FeedStateOp(entryId: 3, read: true);
        const b = FeedStateOp(entryId: 3, starred: true);
        final merged = a.merge(b);
        expect(
          merged,
          const FeedStateOp(entryId: 3, read: true, starred: true),
        );
        expect(FeedStateOp.fromJson(merged.toJson()), merged);

        const markOp = FeedMarkAllReadOp(
          feedId: 4,
          folder: 'Tech',
          before: null,
        );
        expect(FeedMarkAllReadOp.fromJson(markOp.toJson()), markOp);
      },
    );
  });

  group('FeedStateChangedEvent', () {
    test('parses entries, markAllRead, and unreadCounts map', () {
      final evt = FeedStateChangedEvent.fromJson({
        'entries': [
          {'feedId': 4, 'entryId': 12, 'read': true, 'starred': false},
        ],
        'markAllRead': true,
        'feedId': 4,
        'folder': 'News',
        'before': '2026-06-15T10:00:00Z',
        'markedCount': 9,
        'unreadCounts': {'4': 0, '7': 3},
      });

      expect(evt.entries, hasLength(1));
      expect(evt.entries.single.entryId, 12);
      expect(evt.markAllRead, isTrue);
      expect(evt.feedId, 4);
      expect(evt.folder, 'News');
      expect(evt.before, DateTime.utc(2026, 6, 15, 10, 0));
      expect(evt.markedCount, 9);
      expect(evt.unreadCounts, {4: 0, 7: 3});
    });
  });

  group('OPML preview and import models (#3718)', () {
    test(
      'parses statuses, defaults unknown status to failed, and round-trips item JSON',
      () {
        expect(OpmlImportItemStatus.fromApi('add'), OpmlImportItemStatus.add);
        expect(
          OpmlImportItemStatus.fromApi('added'),
          OpmlImportItemStatus.added,
        );
        expect(
          OpmlImportItemStatus.fromApi('duplicate'),
          OpmlImportItemStatus.duplicate,
        );
        expect(
          OpmlImportItemStatus.fromApi('failed'),
          OpmlImportItemStatus.failed,
        );
        expect(
          OpmlImportItemStatus.fromApi('unknown'),
          OpmlImportItemStatus.failed,
        );

        final item = OpmlImportItem.fromJson({
          'title': 'Go Blog',
          'url': 'https://go.dev/blog/feed.atom',
          'folder': 'Engineering/Go',
          'siteLink': 'https://go.dev/blog',
          'status': 'added',
          'feedId': 19,
        });
        expect(item.displayTitle, 'Go Blog');
        expect(item.feedId, 19);
        expect(OpmlImportItem.fromJson(item.toJson()), item);

        const fallbackTitle = OpmlImportItem(
          url: 'https://feeds.example/rss.xml',
          status: OpmlImportItemStatus.add,
        );
        expect(fallbackTitle.displayTitle, 'https://feeds.example/rss.xml');

        final preview = OpmlPreviewResult.fromJson({
          'total': 3,
          'toAdd': 1,
          'duplicates': 1,
          'failed': 1,
          'items': [
            {
              'title': 'New Feed',
              'url': 'https://feeds.example/new.xml',
              'folder': 'News',
              'status': 'add',
            },
            {
              'title': 'Dup Feed',
              'url': 'https://feeds.example/dup.xml',
              'folder': '',
              'status': 'duplicate',
              'reason': 'already subscribed',
            },
            {
              'title': 'Private Feed',
              'url': 'http://127.0.0.1/feed.xml',
              'folder': '',
              'status': 'failed',
              'reason': 'that address is not allowed',
            },
          ],
        });
        expect(preview.total, 3);
        expect(preview.toAdd, 1);
        expect(preview.duplicates, 1);
        expect(preview.failed, 1);
        expect(preview.items[2].status, OpmlImportItemStatus.failed);

        final imported = OpmlImportResult.fromJson({
          'total': 2,
          'added': 1,
          'duplicates': 1,
          'failed': 0,
          'items': [item.toJson()],
        });
        expect(imported.added, 1);
        expect(imported.items.single.feedId, 19);
      },
    );
  });
}
