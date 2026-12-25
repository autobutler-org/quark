import 'package:quark/models/chat_channel_keys.dart';
import 'package:quark/models/chat_message.dart';

/// What the read cache keeps of one channel's timeline (#5430): its newest
/// messages, still the ciphertext the Quark served, and its membership and
/// key events.
class ChatCachedWindow {
  /// Builds a window explicitly; tests use it.
  const ChatCachedWindow({
    required this.messages,
    this.events = const [],
    this.hasOlder = true,
  });

  /// The messages, oldest first, with no gap between them.
  final List<ChatMessage> messages;

  /// The channel's events as last read.
  final List<ChatChannelEvent> events;

  /// Whether the Quark may hold messages older than the first of [messages].
  final bool hasOlder;

  /// This window as [ChatCachedWindow.fromJson] reads it.
  Map<String, dynamic> toJson() => {
    'messages': [for (final m in messages) m.toJson()],
    'events': [for (final e in events) e.toJson()],
    'hasOlder': hasOlder,
  };

  /// Reads a window the cache wrote.
  factory ChatCachedWindow.fromJson(Map<String, dynamic> json) =>
      ChatCachedWindow(
        messages: [
          for (final m in json['messages'] as List? ?? const [])
            ChatMessage.fromJson(m as Map<String, dynamic>),
        ],
        events: [
          for (final e in json['events'] as List? ?? const [])
            ChatChannelEvent.fromJson(e as Map<String, dynamic>),
        ],
        hasOlder: json['hasOlder'] as bool? ?? true,
      );
}
