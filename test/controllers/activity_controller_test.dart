import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/activity_controller.dart';
import 'package:quark/models/activity_event.dart';
import 'package:quark/utils/error_text.dart';

/// The state behind Account activity and the Activity log (#5448): paging
/// older events in, and telling the Quark what has been seen exactly once.
void main() {
  ActivityEvent event(int id) => ActivityEvent(
    id: id,
    occurredAt: DateTime(2026, 12, id),
    action: 'account.enabled',
  );

  test('loads the newest page and marks its newest event seen', () async {
    final seen = <int>[];
    var bell = 0;
    final c = ActivityController(
      list: ({before}) async =>
          ActivityPage(events: [event(9), event(8)], nextBefore: 8),
      markSeen: (id) async => seen.add(id),
      onSeen: () => bell++,
    );

    await c.load();

    expect(c.hasLoaded, isTrue);
    expect(c.error, isNull);
    expect(c.events.map((e) => e.id), [9, 8]);
    expect(c.hasMore, isTrue);
    expect(seen, [9]);
    expect(bell, 1);

    // Nothing newer came, so nothing more is marked.
    await c.load();
    expect(seen, [9]);
    expect(bell, 1);
  });

  test('an empty log marks nothing seen', () async {
    final seen = <int>[];
    final c = ActivityController(
      list: ({before}) async => const ActivityPage(events: []),
      markSeen: (id) async => seen.add(id),
    );

    await c.load();

    expect(c.hasLoaded, isTrue);
    expect(c.events, isEmpty);
    expect(c.hasMore, isFalse);
    expect(seen, isEmpty);
  });

  test('Show older adds the next page under the first', () async {
    final asked = <int?>[];
    final c = ActivityController(
      list: ({before}) async {
        asked.add(before);
        return before == null
            ? ActivityPage(events: [event(9), event(8)], nextBefore: 8)
            : ActivityPage(events: [event(7)]);
      },
      markSeen: (_) async {},
    );

    await c.load();
    await c.loadMore();

    expect(asked, [null, 8]);
    expect(c.events.map((e) => e.id), [9, 8, 7]);
    expect(c.hasMore, isFalse);
    expect(c.isLoadingMore, isFalse);

    // The last page has no cursor, so asking again fetches nothing.
    await c.loadMore();
    expect(asked, [null, 8]);
  });

  test('a failed older page keeps the rows and says why', () async {
    final c = ActivityController(
      list: ({before}) async => before == null
          ? ActivityPage(events: [event(9)], nextBefore: 9)
          : throw const ApiException(500),
      markSeen: (_) async {},
    );

    await c.load();
    await c.loadMore();

    expect(c.events.map((e) => e.id), [9]);
    expect(c.moreError, isA<ApiException>());
    expect(c.error, isNull);
    expect(c.hasMore, isTrue, reason: 'so the person can try again');
    expect(c.isLoadingMore, isFalse);
  });

  test('a failed first load says why and marks nothing seen', () async {
    final seen = <int>[];
    final c = ActivityController(
      list: ({before}) async => throw const ApiException(403),
      markSeen: (id) async => seen.add(id),
    );

    await c.load();

    expect(c.hasLoaded, isFalse);
    expect(c.error, isA<ApiException>());
    expect(seen, isEmpty);
  });

  test('a failed refresh keeps the rows already shown', () async {
    var fail = false;
    final c = ActivityController(
      list: ({before}) async => fail
          ? throw const ApiException(500)
          : ActivityPage(events: [event(9)]),
      markSeen: (_) async {},
    );

    await c.load();
    fail = true;
    await c.load();

    expect(c.hasLoaded, isTrue);
    expect(c.events.map((e) => e.id), [9]);
    expect(c.error, isA<ApiException>());
  });

  test('failing to mark seen is tried again on the next load', () async {
    var fail = true;
    final seen = <int>[];
    var bell = 0;
    final c = ActivityController(
      list: ({before}) async => ActivityPage(events: [event(9)]),
      markSeen: (id) async {
        if (fail) throw const ApiException(500);
        seen.add(id);
      },
      onSeen: () => bell++,
    );

    await c.load();
    expect(c.error, isNull, reason: 'the list itself loaded');
    expect(bell, 0);

    fail = false;
    await c.load();
    expect(seen, [9]);
    expect(bell, 1);
  });

  test('an older page of a list since reloaded is dropped', () async {
    final older = Completer<ActivityPage>();
    final c = ActivityController(
      list: ({before}) => before == null
          ? Future.value(ActivityPage(events: [event(9)], nextBefore: 9))
          : older.future,
      markSeen: (_) async {},
    );

    await c.load();
    final more = c.loadMore();
    await c.load();
    older.complete(ActivityPage(events: [event(1)]));
    await more;

    expect(c.events.map((e) => e.id), [9]);
    expect(c.isLoadingMore, isFalse);
  });

  test('an answer after dispose is dropped', () async {
    final page = Completer<ActivityPage>();
    final seen = <int>[];
    final c = ActivityController(
      list: ({before}) => page.future,
      markSeen: (id) async => seen.add(id),
    );

    final load = c.load();
    c.dispose();
    page.complete(ActivityPage(events: [event(9)]));
    await load;

    expect(seen, isEmpty);
  });
}
