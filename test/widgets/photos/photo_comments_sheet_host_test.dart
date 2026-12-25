import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_comments_controller.dart';
import 'package:quark/models/photo_comments.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/widgets/photos/photo_comments_sheet_host.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  late StreamController<FileEvent> events;
  late List<PhotoComment> comments;
  Object? failWith;

  PhotoCommentThread thread() =>
      PhotoCommentThread(comments: List.of(comments), reactions: const []);

  PhotoCommentsController controller() => PhotoCommentsController(
    albumId: 7,
    itemId: 42,
    events: events.stream,
    loadThread: (_, _) async => thread(),
    addComment: (_, _, text) async {
      if (failWith case final error?) throw error;
      comments.add(
        PhotoComment(
          id: 2,
          username: 'alice',
          text: text,
          createdAt: DateTime.utc(2026, 12, 24, 10),
          canEdit: true,
          canDelete: true,
        ),
      );
      return thread();
    },
    editComment: (_, _, _, _) async => thread(),
    deleteComment: (_, _, id) async {
      comments.removeWhere((comment) => comment.id == id);
      return thread();
    },
    setReaction: (_, _, _) async => thread(),
    markSeen: (_, _) async {},
  );

  setUp(() {
    events = StreamController<FileEvent>.broadcast();
    failWith = null;
    comments = [
      PhotoComment(
        id: 1,
        username: 'bob',
        text: 'Ha!',
        createdAt: DateTime.utc(2026, 12, 24, 9),
        canDelete: true,
      ),
    ];
  });

  tearDown(() => events.close());

  Future<bool?> open(WidgetTester tester) async {
    bool? changed;
    final active = controller();
    addTearDown(active.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(
          QuarkThemeColor.classic.tokensFor(Brightness.light),
          Brightness.light,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                changed = await showPhotoCommentsSheet(
                  context,
                  albumId: 7,
                  itemId: 42,
                  photoName: 'beach.jpg',
                  controller: active,
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return changed;
  }

  testWidgets('shows the photo\'s comments and sends a new one', (
    tester,
  ) async {
    await open(tester);

    expect(find.text('Comments on beach.jpg'), findsOneWidget);
    expect(find.text('Ha!'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('photo_comment_input')),
      'So sweet',
    );
    await tester.pump();
    await tester.ensureVisible(
      find.byKey(const ValueKey('photo_comment_send')),
    );
    await tester.tap(find.byKey(const ValueKey('photo_comment_send')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('photo_comment_2')), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('photo_comment_input')))
          .controller!
          .text,
      isEmpty,
    );
  });

  testWidgets('a failed send says so and keeps what was typed', (tester) async {
    await open(tester);
    failWith = Exception('SocketException: secret detail');

    await tester.enterText(
      find.byKey(const ValueKey('photo_comment_input')),
      'Lost?',
    );
    await tester.pump();
    await tester.ensureVisible(
      find.byKey(const ValueKey('photo_comment_send')),
    );
    await tester.tap(find.byKey(const ValueKey('photo_comment_send')));
    await tester.pumpAndSettle();

    expect(find.textContaining("Couldn't send your comment"), findsOneWidget);
    expect(find.textContaining('SocketException'), findsNothing);
    expect(find.text('Lost?'), findsOneWidget);
  });

  testWidgets('a delete asks first', (tester) async {
    await open(tester);

    await tester.tap(find.byKey(const ValueKey('photo_comment_delete_1')));
    await tester.pumpAndSettle();
    expect(find.text('Delete this comment?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Ha!'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('photo_comment_delete_1')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Ha!'), findsNothing);
    expect(find.byKey(const ValueKey('photo_comments_empty')), findsOneWidget);
  });
}
