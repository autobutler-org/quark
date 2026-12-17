import 'package:flutter/foundation.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/utils/chat_config.dart';

/// A chain of repeated quote-replies in a channel that could continue in a
/// side conversation (#4435), worked out on this device from decrypted
/// messages.
///
/// Chat is end-to-end encrypted, so quote-reply links (`replyTo`) exist only
/// inside decrypted messages on the client; the Quark never inspects them.
@immutable
class ChatBranchSuggestionMatch {
  /// Creates a match for [root] with [replyCount] decrypted quote-replies.
  const ChatBranchSuggestionMatch({
    required this.root,
    required this.replyCount,
    required this.latestReplyId,
    required this.isFromActiveReply,
  });

  /// The root channel message the quote-replies all trace back to.
  final ChatTimelineMessage root;

  /// How many decrypted quote-replies in the loaded timeline trace back to
  /// [root].
  final int replyCount;

  /// The newest message id among those replies.
  final int latestReplyId;

  /// True when triggered because the user is currently composing a quote-reply
  /// to a message in [root]'s chain.
  final bool isFromActiveReply;
}

/// Finds a repeated quote-reply chain in [entries] that should be offered a
/// side conversation (#4435), or null when none qualifies.
///
/// Direct quote-replies to a message and quote-replies to replies of it all
/// trace back to the same root message. A root qualifies only when it is a
/// loaded, decrypted, non-poll message that does not already have a live side
/// conversation, is not currently open as [openBranchRootId], and is not in
/// [dismissedRootIds].
///
/// When [replyingToId] is set and belongs to a qualifying root whose chain
/// already has at least `minReplies - 1` replies (so the reply being written
/// reaches [minReplies]), that root is returned immediately, even if the chain
/// is older than [recentMessages]. Otherwise, among qualifying roots with at
/// least [minReplies] replies whose newest reply lies within the last
/// [recentMessages] messages of [entries], the most recently active root wins.
ChatBranchSuggestionMatch? findBranchSuggestion(
  List<ChatTimelineEntry> entries, {
  int? replyingToId,
  Set<int> dismissedRootIds = const {},
  int? openBranchRootId,
  int minReplies = ChatConfig.branchSuggestionMinReplies,
  int recentMessages = ChatConfig.branchSuggestionRecentMessages,
}) {
  if (minReplies <= 0 || entries.isEmpty) return null;

  final messages = <ChatTimelineMessage>[
    for (final entry in entries)
      if (entry is ChatTimelineMessage) entry,
  ];
  if (messages.isEmpty) return null;

  final byId = <int, ChatTimelineMessage>{
    for (final m in messages) m.message.id: m,
  };

  /// Walks `replyTo` links from [startId] up to its loaded root message id,
  /// or returns null if the chain leaves the loaded window, loops, or lands on
  /// an ineligible root.
  int? eligibleRootOf(int startId) {
    var current = byId[startId];
    if (current == null) return null;
    final visited = <int>{startId};
    while (current!.state == ChatMessageState.ready &&
        current.replyTo != null) {
      final parentId = current.replyTo!;
      if (!visited.add(parentId)) return null;
      final parent = byId[parentId];
      if (parent == null) return null;
      current = parent;
    }
    final rootId = current.message.id;
    if (current.state != ChatMessageState.ready) return null;
    if (current.question != null || current.message.poll != null) return null;
    if ((current.message.branch?.replyCount ?? 0) > 0) return null;
    if (openBranchRootId == rootId || dismissedRootIds.contains(rootId)) {
      return null;
    }
    return rootId;
  }

  final counts = <int, int>{};
  final latestId = <int, int>{};
  final latestIndex = <int, int>{};

  for (var i = 0; i < messages.length; i++) {
    final m = messages[i];
    if (m.state != ChatMessageState.ready || m.replyTo == null) continue;
    final rootId = eligibleRootOf(m.message.id);
    if (rootId == null || rootId == m.message.id) continue;
    counts[rootId] = (counts[rootId] ?? 0) + 1;
    latestId[rootId] = m.message.id;
    latestIndex[rootId] = i;
  }

  if (replyingToId != null) {
    final activeRootId = eligibleRootOf(replyingToId);
    if (activeRootId != null) {
      final existing = counts[activeRootId] ?? 0;
      if (existing + 1 >= minReplies) {
        return ChatBranchSuggestionMatch(
          root: byId[activeRootId]!,
          replyCount: existing,
          latestReplyId: latestId[activeRootId] ?? activeRootId,
          isFromActiveReply: true,
        );
      }
    }
  }

  final windowStart = messages.length > recentMessages
      ? messages.length - recentMessages
      : 0;
  int? bestRootId;
  var bestIndex = -1;
  var bestReplyId = -1;
  for (final MapEntry(key: rootId, value: count) in counts.entries) {
    if (count < minReplies) continue;
    final index = latestIndex[rootId]!;
    if (index < windowStart) continue;
    final replyId = latestId[rootId]!;
    if (index > bestIndex || (index == bestIndex && replyId > bestReplyId)) {
      bestRootId = rootId;
      bestIndex = index;
      bestReplyId = replyId;
    }
  }
  if (bestRootId == null) return null;
  return ChatBranchSuggestionMatch(
    root: byId[bestRootId]!,
    replyCount: counts[bestRootId]!,
    latestReplyId: bestReplyId,
    isFromActiveReply: false,
  );
}
