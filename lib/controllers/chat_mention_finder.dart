import 'package:flutter/foundation.dart';
import 'package:quark/controllers/chat_channel_keys_controller.dart';
import 'package:quark/controllers/chat_keys_controller.dart';
import 'package:quark/controllers/chat_unread_mentions_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/services/chat_channels_service.dart';
import 'package:quark/services/chat_messages_service.dart';

/// Whether a new chat message mentions the signed-in account, for a channel
/// that alerts on mentions only (#5629).
///
/// A mention is only text inside the encrypted message (#2623), so this opens
/// the message on the device, in memory, and keeps nothing. The Quark is asked
/// for the channel's keys, members and messages, as when the channel is
/// opened, and never told what was found.
///
/// Every answer is false when the message can't be opened: chat is locked, as
/// in a background check, or the channel's key has not arrived. Nothing here
/// throws.
class ChatMentionFinder {
  /// Builds a finder. Every collaborator has a real default; tests pass
  /// fakes. [openMessage] is a message's text, or null when it won't open.
  ChatMentionFinder({
    bool Function()? isUnlocked,
    Future<void> Function(int channelId)? ensureKeys,
    String? Function(ChatMessage message) openMessage =
        ChatUnreadMentionsController.textOf,
    Future<List<ChatMember>> Function(int channelId) listMembers =
        ChatChannelsService.listMembers,
    Future<List<ChatMessage>> Function(int channelId, {int? limit})
        fetchMessages =
        ChatMessagesService.fetchMessages,
  }) : _isUnlocked =
           isUnlocked ?? (() => ChatKeysController.instance.isUnlocked),
       _ensureKeys =
           ensureKeys ?? ChatChannelKeysController.instance.ensureKeys,
       _openMessage = openMessage,
       _listMembers = listMembers,
       _fetchMessages = fetchMessages;

  final bool Function() _isUnlocked;
  final Future<void> Function(int channelId) _ensureKeys;
  final String? Function(ChatMessage message) _openMessage;
  final Future<List<ChatMember>> Function(int channelId) _listMembers;
  final Future<List<ChatMessage>> Function(int channelId, {int? limit})
  _fetchMessages;

  /// Whether the message a `chat_message_created` event carries, [json],
  /// mentions account [userId] in [channel].
  Future<bool> inEvent(ChatChannel channel, Object? json, int? userId) =>
      _any(channel, userId, () async {
        if (json is! Map) return const [];
        return [ChatMessage.fromJson(json.cast<String, dynamic>())];
      });

  /// Whether one of [channel]'s messages after [after] mentions account
  /// [userId]. Reads the newest page only, and no side conversation.
  Future<bool> after(ChatChannel channel, int after, int? userId) => _any(
    channel,
    userId,
    () async => [
      for (final m in await _fetchMessages(
        channel.id,
        limit: ChatMessagesService.maxPage,
      ))
        if (m.id > after) m,
    ],
  );

  Future<bool> _any(
    ChatChannel channel,
    int? userId,
    Future<List<ChatMessage>> Function() load,
  ) async {
    // In an anonymous channel the account is its pseudonym (#2949), never
    // its account id.
    final me = channel.anonymous ? channel.selfId : userId;
    if (me == null || !_isUnlocked()) return false;
    try {
      final messages = [
        for (final m in await load())
          if (!m.isDeleted && m.authorId != me) m,
      ];
      if (messages.any((m) => _openMessage(m) == null)) {
        await _ensureKeys(channel.id);
      }
      final opened = [
        for (final m in messages)
          if (_openMessage(m) case final text? when text.contains('@'))
            (authorId: m.authorId, text: text),
      ];
      if (opened.isEmpty) return false;
      final members = await _listMembers(channel.id);
      return opened.any(
        (m) => members.mentions(m.text, authorId: m.authorId, userId: me),
      );
    } catch (e) {
      debugPrint(
        '[chat_mention_finder.dart] channel ${channel.id} not read: $e',
      );
      return false;
    }
  }
}
