import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/chat_nicknames_controller.dart';
import 'package:quark/services/events_service.dart';

/// A Quark's chat nicknames (#5386) in memory, and the [controller] reading
/// them for account 7. [requests] records everything asked of the Quark.
class FakeChatNicknames {
  /// Nicknames by account id; null [nicknames] is a Quark without the route.
  FakeChatNicknames([this.nicknames = const {}]);

  /// What each account id is called on the Quark.
  static const usernames = {7: 'ada', 8: 'bob', 9: 'cy'};

  /// What the Quark holds.
  Map<int, String>? nicknames;

  /// Every request, in order: `list`, `set Annie`, `clear 8`.
  final List<String> requests = [];

  /// Holds the next answers back until it completes.
  Completer<void>? gate;

  /// What the next request fails with; stays until cleared.
  Object? error;

  /// The Quark and session in use; null is signed out.
  final ValueNotifier<String?> account = ValueNotifier('home');

  /// The Quark's events.
  final StreamController<FileEvent> events = StreamController.broadcast();

  Future<void> _ask(String request) async {
    requests.add(request);
    await gate?.future;
    if (error case final error?) throw error;
  }

  /// The controller under test, on this Quark.
  late final ChatNicknamesController controller = ChatNicknamesController(
    list: () async {
      final answer = nicknames;
      await _ask('list');
      return answer == null
          ? null
          : [
              for (final MapEntry(key: id, value: nickname) in answer.entries)
                (userId: id, username: usernames[id]!, nickname: nickname),
            ];
    },
    set: (nickname) async {
      await _ask('set $nickname');
      nicknames = nickname.isEmpty
          ? ({...?nicknames}..remove(7))
          : {...?nicknames, 7: nickname};
    },
    clear: (userId) async {
      await _ask('clear $userId');
      nicknames = {...?nicknames}..remove(userId);
    },
    userId: () => 7,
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
