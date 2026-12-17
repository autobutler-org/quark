import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/models/chat_poll.dart';
import 'package:quark/utils/chat_branch_suggestion.dart';

ChatTimelineMessage _msg(
  int id, {
  int author = 1,
  String text = 'hello',
  ChatMessageState state = ChatMessageState.ready,
  int? replyTo,
  ChatBranch? branch,
  ChatPoll? poll,
  ChatPollQuestion? question,
}) => ChatTimelineMessage(
  message: ChatMessage(
    id: id,
    channelId: 1,
    authorId: author,
    keyVersion: 1,
    ciphertext: null,
    createdAt: DateTime.utc(2026, 12, 1, 10, id),
    branch: branch,
    poll: poll,
  ),
  state: state,
  text: state == ChatMessageState.ready ? text : null,
  replyTo: replyTo,
  question: question,
);

/// Client-side detection of repeated quote-reply chains (#4435) from decrypted
/// messages.
void main() {
  test('suggests after three direct quote-replies to one message', () {
    final entries = [
      _msg(1, text: 'The sink is leaking'),
      _msg(2, text: 'Did you shut the valve?', replyTo: 1),
      _msg(3, text: 'Yes, under the cabinet', replyTo: 1),
      _msg(4, text: 'I put a bucket there too', replyTo: 1),
    ];

    final match = findBranchSuggestion(entries);
    expect(match, isNotNull);
    expect(match!.root.message.id, 1);
    expect(match.replyCount, 3);
    expect(match.latestReplyId, 4);
    expect(match.isFromActiveReply, isFalse);
  });

  test('traces nested quote-replies back to their original root', () {
    final entries = [
      _msg(10, text: 'The sink is leaking'),
      _msg(11, text: 'Did you shut the valve?', replyTo: 10),
      _msg(12, text: 'Yes, under the cabinet', replyTo: 11),
      _msg(13, text: 'Great, I will call the plumber', replyTo: 12),
    ];

    final match = findBranchSuggestion(entries);
    expect(match, isNotNull);
    expect(match!.root.message.id, 10);
    expect(match.replyCount, 3);
    expect(match.latestReplyId, 13);
  });

  test('does not suggest below the minimum reply threshold', () {
    final entries = [
      _msg(1, text: 'The sink is leaking'),
      _msg(2, text: 'Did you shut the valve?', replyTo: 1),
      _msg(3, text: 'Yes', replyTo: 2),
    ];

    expect(findBranchSuggestion(entries), isNull);
  });

  test('suggests early when actively replying would reach the threshold', () {
    final entries = [
      _msg(1, text: 'The sink is leaking'),
      _msg(2, text: 'Did you shut the valve?', replyTo: 1),
      _msg(3, text: 'Yes', replyTo: 2),
    ];

    final match = findBranchSuggestion(entries, replyingToId: 3);
    expect(match, isNotNull);
    expect(match!.root.message.id, 1);
    expect(match.replyCount, 2);
    expect(match.isFromActiveReply, isTrue);
  });

  test('skips roots that already have a live side conversation', () {
    final entries = [
      _msg(
        1,
        text: 'The sink is leaking',
        branch: ChatBranch(
          replyCount: 1,
          lastReplyAt: DateTime.utc(2026, 12, 1, 10, 5),
        ),
      ),
      _msg(2, text: 'Copy 1', replyTo: 1),
      _msg(3, text: 'Copy 2', replyTo: 1),
      _msg(4, text: 'Copy 3', replyTo: 1),
    ];

    expect(findBranchSuggestion(entries), isNull);
    expect(findBranchSuggestion(entries, replyingToId: 4), isNull);
  });

  test('skips deleted, waiting, unreadable, and poll roots', () {
    for (final badRoot in [
      _msg(1, state: ChatMessageState.deleted),
      _msg(1, state: ChatMessageState.waiting),
      _msg(1, state: ChatMessageState.unreadable),
      _msg(
        1,
        poll: const ChatPoll(
          allowChange: true,
          anonymous: false,
          resultsAfterClose: false,
        ),
      ),
    ]) {
      final entries = [
        badRoot,
        _msg(2, replyTo: 1),
        _msg(3, replyTo: 1),
        _msg(4, replyTo: 1),
      ];
      expect(findBranchSuggestion(entries), isNull);
    }
  });

  test('ignores chains whose root is outside the loaded window', () {
    final entries = [
      _msg(2, replyTo: 1),
      _msg(3, replyTo: 2),
      _msg(4, replyTo: 3),
    ];
    expect(findBranchSuggestion(entries), isNull);
  });

  test('guards against cyclic reply references without looping', () {
    final entries = [
      _msg(1, replyTo: 2),
      _msg(2, replyTo: 1),
      _msg(3, replyTo: 1),
      _msg(4, replyTo: 4),
    ];
    expect(findBranchSuggestion(entries), isNull);
    expect(findBranchSuggestion(entries, replyingToId: 1), isNull);
  });

  test('respects dismissedRootIds and openBranchRootId', () {
    final entries = [
      _msg(1, text: 'Topic A'),
      _msg(2, replyTo: 1),
      _msg(3, replyTo: 1),
      _msg(4, replyTo: 1),
    ];

    expect(findBranchSuggestion(entries, dismissedRootIds: {1}), isNull);
    expect(findBranchSuggestion(entries, openBranchRootId: 1), isNull);
  });

  test('fades out old chains once newer messages push them out of window', () {
    final entries = [
      _msg(1, text: 'Old topic'),
      _msg(2, replyTo: 1),
      _msg(3, replyTo: 1),
      _msg(4, replyTo: 1),
      for (var i = 5; i < 25; i++) _msg(i, text: 'Unrelated $i'),
    ];

    expect(findBranchSuggestion(entries, recentMessages: 15), isNull);
    // Actively replying to the old chain still triggers the suggestion.
    final active = findBranchSuggestion(
      entries,
      replyingToId: 4,
      recentMessages: 15,
    );
    expect(active, isNotNull);
    expect(active!.root.message.id, 1);
    expect(active.isFromActiveReply, isTrue);
  });

  test('picks the most recently active chain when multiple qualify', () {
    final entries = [
      _msg(1, text: 'First topic'),
      _msg(2, text: 'Second topic'),
      _msg(3, replyTo: 1),
      _msg(4, replyTo: 1),
      _msg(5, replyTo: 1),
      _msg(6, replyTo: 2),
      _msg(7, replyTo: 2),
      _msg(8, replyTo: 2),
    ];

    final match = findBranchSuggestion(entries);
    expect(match, isNotNull);
    expect(match!.root.message.id, 2);
  });
}
