import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photo_comment_summaries_controller.dart';
import 'package:quark/controllers/photo_comments_controller.dart';
import 'package:quark/models/photo_comments.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark_widgets/quark_widgets.dart';

PhotoComment _comment(int id, String username, String text) => PhotoComment(
  id: id,
  username: username,
  text: text,
  createdAt: DateTime.utc(2026, 12, 24, 9, id),
  canEdit: username == 'alice',
  canDelete: true,
);

/// A fake Quark holding one photo's comments, which answers the thread after
/// every change the way the API does.
class _FakeQuark {
  final comments = <PhotoComment>[_comment(1, 'bob', 'Ha!')];
  PhotoReactionKind? mine;
  int loads = 0;
  int seen = 0;
  Object? failWith;

  PhotoCommentThread get thread => PhotoCommentThread(
    comments: List.of(comments),
    reactions: [
      if (mine case final kind?)
        PhotoReactionEntry(username: 'alice', kind: kind),
    ],
    myReaction: mine,
  );

  Future<PhotoCommentThread> answer(void Function() change) async {
    if (failWith case final error?) throw error;
    change();
    return thread;
  }

  PhotoCommentsController controller(Stream<FileEvent> events) =>
      PhotoCommentsController(
        albumId: 7,
        itemId: 42,
        events: events,
        loadThread: (_, _) => answer(() => loads++),
        addComment: (_, _, text) => answer(
          () => comments.add(_comment(comments.length + 1, 'alice', text)),
        ),
        editComment: (_, _, id, text) => answer(() {
          final at = comments.indexWhere((comment) => comment.id == id);
          comments[at] = _comment(id, 'alice', text);
        }),
        deleteComment: (_, _, id) =>
            answer(() => comments.removeWhere((comment) => comment.id == id)),
        setReaction: (_, _, reaction) =>
            answer(() => mine = PhotoReactionKind.tryParse(reaction)),
        markSeen: (_, _) async => seen++,
      );
}

void main() {
  late StreamController<FileEvent> events;
  late _FakeQuark quark;
  late PhotoCommentsController controller;

  setUp(() {
    events = StreamController<FileEvent>.broadcast();
    quark = _FakeQuark();
    controller = quark.controller(events.stream);
  });

  tearDown(() async {
    controller.dispose();
    await events.close();
  });

  test('loads the thread and marks it seen', () async {
    expect(controller.hasLoaded, isFalse);
    await controller.load();

    expect(controller.hasLoaded, isTrue);
    expect(controller.comments.single.text, 'Ha!');
    expect(controller.myReaction, isNull);
    expect(quark.seen, 1);
    expect(controller.changed, isFalse);
  });

  test('send, edit and delete show the thread the Quark answers', () async {
    await controller.load();

    expect(await controller.send('So sweet'), isNull);
    expect(controller.comments.map((c) => c.text), ['Ha!', 'So sweet']);
    expect(controller.sentCount, 1);
    expect(controller.isSending, isFalse);

    expect(await controller.edit(2, 'So very sweet'), isNull);
    expect(controller.comments.last.text, 'So very sweet');
    expect(controller.sentCount, 2);
    expect(controller.busyCommentIds, isEmpty);

    expect(await controller.delete(1), isNull);
    expect(controller.comments.single.id, 2);
    expect(controller.sentCount, 2);
    expect(controller.changed, isTrue);
  });

  test('a failed send returns the error and keeps the box', () async {
    await controller.load();
    final failure = Exception('offline');
    quark.failWith = failure;

    expect(await controller.send('Lost?'), failure);
    expect(controller.sentCount, 0);
    expect(controller.isSending, isFalse);
    expect(controller.comments.single.text, 'Ha!');
    expect(controller.changed, isFalse);
  });

  test('a failed load keeps the error until one succeeds', () async {
    quark.failWith = Exception('offline');
    await controller.load();
    expect(controller.error, isNotNull);
    expect(controller.hasLoaded, isFalse);

    quark.failWith = null;
    await controller.load();
    expect(controller.error, isNull);
    expect(controller.hasLoaded, isTrue);
  });

  test('sets and takes back a reaction', () async {
    await controller.load();

    expect(await controller.react(PhotoReactionKind.heart), isNull);
    expect(controller.myReaction, PhotoReactionKind.heart);
    expect(controller.reactions.single.username, 'alice');

    expect(await controller.react(null), isNull);
    expect(controller.myReaction, isNull);
    expect(controller.reactions, isEmpty);
    expect(controller.isReacting, isFalse);
  });

  test('reloads only for an event naming this photo, or a resync', () async {
    await controller.load();
    expect(quark.loads, 1);

    events.add(
      const FileEvent(
        kind: 'photo_comments_changed',
        path: '',
        data: {'albumId': 7, 'itemId': 99},
      ),
    );
    events.add(
      const FileEvent(
        kind: 'photo_comments_changed',
        path: '',
        data: {'albumId': 8, 'itemId': 42},
      ),
    );
    await pumpEventQueue();
    expect(quark.loads, 1);

    quark.comments.add(_comment(5, 'bob', 'Me again'));
    events.add(
      const FileEvent(
        kind: 'photo_comments_changed',
        path: '',
        data: {'albumId': 7, 'itemId': 42},
      ),
    );
    await pumpEventQueue();
    expect(quark.loads, 2);
    expect(controller.comments.last.text, 'Me again');

    events.add(const FileEvent(kind: 'resync', path: ''));
    await pumpEventQueue();
    expect(quark.loads, 3);
  });

  group('PhotoCommentSummariesController', () {
    test('counts the showing album and follows its events', () async {
      final asked = <int>[];
      var counts = const {
        42: PhotoCommentSummary(itemId: 42, commentCount: 2, unseenCount: 1),
      };
      final summaries = PhotoCommentSummariesController(
        events: events.stream,
        loadSummaries: (albumId) async {
          asked.add(albumId);
          return counts;
        },
      );
      addTearDown(summaries.dispose);

      await summaries.showAlbum(7);
      expect(asked, [7]);
      expect(summaries.summaries[42]?.commentCount, 2);

      // Naming the album already showing asks nothing.
      await summaries.showAlbum(7);
      expect(asked, [7]);

      counts = const {42: PhotoCommentSummary(itemId: 42, commentCount: 3)};
      events.add(
        const FileEvent(
          kind: 'photo_comments_changed',
          path: '',
          data: {'albumId': 8, 'itemId': 1},
        ),
      );
      await pumpEventQueue();
      expect(asked, [7]);
      events.add(
        const FileEvent(
          kind: 'photo_comments_changed',
          path: '',
          data: {'albumId': 7, 'itemId': 42},
        ),
      );
      await pumpEventQueue();
      expect(asked, [7, 7]);
      expect(summaries.summaries[42]?.commentCount, 3);

      // Leaving the album clears its counts and asks nothing.
      await summaries.showAlbum(null);
      expect(summaries.summaries, isEmpty);
      events.add(const FileEvent(kind: 'resync', path: ''));
      await pumpEventQueue();
      expect(asked, [7, 7]);
    });

    test('a failed load keeps the counts it had', () async {
      var fail = false;
      final summaries = PhotoCommentSummariesController(
        events: events.stream,
        loadSummaries: (_) async {
          if (fail) throw Exception('offline');
          return const {42: PhotoCommentSummary(itemId: 42, commentCount: 2)};
        },
      );
      addTearDown(summaries.dispose);

      await summaries.showAlbum(7);
      fail = true;
      await summaries.refresh();
      expect(summaries.summaries[42]?.commentCount, 2);
    });
  });
}
