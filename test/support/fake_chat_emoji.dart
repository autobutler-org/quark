// cspell:ignore MIQAAAABJRU Jggg
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/chat_emoji_controller.dart';
import 'package:quark/services/events_service.dart';

/// A 1x1 PNG, the picture of every emoji a [FakeChatEmoji] holds.
final Uint8List emojiPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGA'
  'hKmMIQAAAABJRU5ErkJggg==',
);

/// A Quark's household emoji (#5366) in memory, and the [controller] reading
/// them. [requests] records everything asked of the Quark.
class FakeChatEmoji {
  /// Emoji by name, with their versions; null [emoji] is a Quark without the
  /// routes.
  FakeChatEmoji([this.emoji = const {}]);

  /// What the Quark holds.
  Map<String, int>? emoji;

  /// Every request, in order: `list`, `read our-dog 1`, `add our-dog`,
  /// `remove our-dog`.
  final List<String> requests = [];

  /// Emoji whose picture fails to download.
  final Set<String> broken = {};

  /// Holds the next answers back until it completes.
  Completer<void>? gate;

  /// What [ChatEmojiController.add] is refused with.
  Object? addError;

  /// What [ChatEmojiController.remove] is refused with.
  Object? removeError;

  /// What a list fails with.
  Object? listError;

  /// The Quark and session in use; null is signed out.
  final ValueNotifier<String?> account = ValueNotifier('home');

  /// The Quark's events.
  final StreamController<FileEvent> events = StreamController.broadcast();

  /// The controller under test, on this Quark.
  late final ChatEmojiController controller = ChatEmojiController(
    list: () async {
      requests.add('list');
      final answer = emoji;
      final error = listError;
      await gate?.future;
      if (error != null) throw error;
      return answer;
    },
    read: (name, version) async {
      requests.add('read $name $version');
      await gate?.future;
      if (broken.contains(name)) throw Exception('no picture');
      return Uint8List.fromList(emojiPng);
    },
    add: (name, {required bytes, required filename}) async {
      requests.add('add $name');
      final error = addError;
      if (error != null) throw error;
      emoji = {...?emoji, name: 1};
    },
    remove: (name) async {
      requests.add('remove $name');
      final error = removeError;
      if (error != null) throw error;
      emoji = {...?emoji}..remove(name);
    },
    scope: () => account.value,
    accountChanges: account,
    events: events.stream,
  );

  /// Releases everything.
  void dispose() {
    controller.dispose();
    account.dispose();
    unawaited(events.close());
  }
}
