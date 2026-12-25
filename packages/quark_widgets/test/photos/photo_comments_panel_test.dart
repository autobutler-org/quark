import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _comments = [
  PhotoCommentEntry(
    id: 1,
    author: 'grandma',
    text:
        "Look at the dog's face! He has been waiting by that door since "
        'breakfast and nobody has the heart to tell him.',
    timeLabel: 'Yesterday, 3:40 PM',
    canDelete: true,
  ),
  PhotoCommentEntry(
    id: 2,
    author: 'alice',
    text: 'He knew.',
    timeLabel: 'Today, 9:05 AM',
    edited: true,
    canEdit: true,
    canDelete: true,
  ),
  PhotoCommentEntry(
    id: 3,
    author: 'bob',
    text: 'Ha!',
    timeLabel: 'Today, 9:10 AM',
  ),
];

const _reactions = [
  PhotoReactionEntry(username: 'grandma', kind: PhotoReactionKind.heart),
  PhotoReactionEntry(username: 'bob', kind: PhotoReactionKind.heart),
  PhotoReactionEntry(username: 'alice', kind: PhotoReactionKind.smile),
];

Widget _panel({
  List<PhotoCommentEntry> comments = _comments,
  List<PhotoReactionEntry> reactions = _reactions,
  PhotoReactionKind? myReaction = PhotoReactionKind.smile,
  int sentCount = 0,
  bool isLoading = false,
  bool isSending = false,
  bool isReacting = false,
  Set<int> busyCommentIds = const {},
  String? error,
  ValueChanged<String>? onSend,
  void Function(PhotoCommentEntry, String)? onEdit,
  ValueChanged<PhotoCommentEntry>? onDelete,
  ValueChanged<PhotoReactionKind?>? onReact,
}) => SingleChildScrollView(
  padding: const EdgeInsets.all(16),
  child: PhotoCommentsPanel(
    comments: comments,
    reactions: reactions,
    myReaction: myReaction,
    sentCount: sentCount,
    isLoading: isLoading,
    isSending: isSending,
    isReacting: isReacting,
    busyCommentIds: busyCommentIds,
    error: error,
    onSend: onSend ?? (_) {},
    onEdit: onEdit ?? (_, _) {},
    onDelete: onDelete ?? (_) {},
    onReact: onReact ?? (_) {},
  ),
);

Finder _key(String key) => find.byKey(ValueKey(key));

void main() {
  testBothViewports('shows reactions, comments and the composer', (
    tester,
    size,
  ) async {
    await pumpAt(tester, _panel(), size: size);

    expect(tester.takeException(), isNull);
    for (final kind in PhotoReactionKind.values) {
      expect(_key('photo_reaction_${kind.apiValue}'), findsOneWidget);
      expect(find.text(kind.label), findsOneWidget);
    }
    expect(find.text('❤️ 2'), findsOneWidget);
    expect(find.text('😊 1'), findsOneWidget);
    expect(find.text('👍'), findsOneWidget);
    expect(_key('photo_comment_1'), findsOneWidget);
    expect(find.text('Today, 9:05 AM · edited'), findsOneWidget);
    expect(_key('photo_comment_input'), findsOneWidget);
    expect(_key('photo_comment_send'), findsOneWidget);
  });

  testLargeText('survives large text', (tester, size) async {
    await pumpAt(tester, _panel(), size: size);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('shows loading, empty and error states', (
    tester,
    size,
  ) async {
    await pumpAt(tester, _panel(isLoading: true), size: size);
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(_key('photo_comment_input'), findsNothing);

    await pumpAt(
      tester,
      _panel(comments: const [], reactions: const [], myReaction: null),
      size: size,
    );
    expect(_key('photo_comments_empty'), findsOneWidget);

    await pumpAt(
      tester,
      _panel(error: "Couldn't send your comment."),
      size: size,
    );
    expect(find.text("Couldn't send your comment."), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('offers Edit and Delete only where the viewer may', (
    tester,
  ) async {
    await pumpAt(tester, _panel());

    expect(_key('photo_comment_edit_1'), findsNothing);
    expect(_key('photo_comment_delete_1'), findsOneWidget);
    expect(_key('photo_comment_edit_2'), findsOneWidget);
    expect(_key('photo_comment_delete_2'), findsOneWidget);
    expect(_key('photo_comment_edit_3'), findsNothing);
    expect(_key('photo_comment_delete_3'), findsNothing);
  });

  testWidgets('sends trimmed text and clears only once it is saved', (
    tester,
  ) async {
    final sent = <String>[];
    await pumpAt(tester, _panel(onSend: sent.add));

    final send = _key('photo_comment_send');
    expect(tester.widget<FilledButton>(send).onPressed, isNull);

    await tester.enterText(_key('photo_comment_input'), '  So sweet  ');
    await tester.pump();
    await tester.ensureVisible(send);
    await tester.tap(send);
    expect(sent, ['So sweet']);

    // Still there until the caller says it was saved.
    await pumpAt(tester, _panel(onSend: sent.add, isSending: true));
    expect(find.text('  So sweet  '), findsOneWidget);
    await pumpAt(tester, _panel(onSend: sent.add, sentCount: 1));
    expect(find.text('  So sweet  '), findsNothing);
  });

  testWidgets('edits a comment through the composer and can cancel', (
    tester,
  ) async {
    final edits = <(int, String)>[];
    await pumpAt(
      tester,
      _panel(onEdit: (comment, text) => edits.add((comment.id, text))),
    );

    await tester.ensureVisible(_key('photo_comment_edit_2'));
    await tester.tap(_key('photo_comment_edit_2'));
    await tester.pump();
    expect(find.text('Save'), findsOneWidget);
    expect(
      tester.widget<TextField>(_key('photo_comment_input')).controller!.text,
      'He knew.',
    );

    await tester.ensureVisible(_key('photo_comment_cancel_edit'));
    await tester.tap(_key('photo_comment_cancel_edit'));
    await tester.pump();
    expect(find.text('Send'), findsOneWidget);
    expect(_key('photo_comment_cancel_edit'), findsNothing);

    await tester.ensureVisible(_key('photo_comment_edit_2'));
    await tester.tap(_key('photo_comment_edit_2'));
    await tester.pump();
    await tester.enterText(_key('photo_comment_input'), 'He always knows.');
    await tester.pump();
    await tester.ensureVisible(_key('photo_comment_send'));
    await tester.tap(_key('photo_comment_send'));
    expect(edits, [(2, 'He always knows.')]);
  });

  testWidgets('reports delete and reactions, taking back the viewer\'s own', (
    tester,
  ) async {
    final deleted = <int>[];
    final reacted = <PhotoReactionKind?>[];
    await pumpAt(
      tester,
      _panel(
        onDelete: (comment) => deleted.add(comment.id),
        onReact: reacted.add,
      ),
    );

    await tester.tap(_key('photo_comment_delete_1'));
    expect(deleted, [1]);

    await tester.tap(_key('photo_reaction_heart'));
    await tester.tap(_key('photo_reaction_smile'));
    expect(reacted, [PhotoReactionKind.heart, null]);
  });

  testWidgets('holds the buttons while a change is in flight', (tester) async {
    final reacted = <PhotoReactionKind?>[];
    await pumpAt(
      tester,
      _panel(isReacting: true, busyCommentIds: const {2}, onReact: reacted.add),
    );

    await tester.tap(_key('photo_reaction_heart'));
    expect(reacted, isEmpty);
    expect(_key('photo_comment_edit_2'), findsNothing);
    expect(_key('photo_comment_delete_2'), findsNothing);
  });
}
