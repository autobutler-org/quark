import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/chat_alerts_controller.dart';
import 'package:quark/controllers/chat_unread_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_nicknames.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/local_alerts.dart';
import 'package:quark_widgets/quark_widgets.dart' show ChatPermission;

/// A phone, a Quark and an account for a [ChatAlertsController] test: account
/// 7, signed in, in the channels [channels], on a phone that allows alerts.
class FakeChatAlerts {
  final events = StreamController<FileEvent>.broadcast();
  final session = ValueNotifier<String?>('token');

  List<ChatChannel> channels = const [
    ChatChannel(id: 1, name: 'general', permissions: _member),
    ChatChannel(id: 2, name: 'family', permissions: _member),
  ];
  Map<String, dynamic> settings = {'themeColor': 'teal'};
  bool supported = true;
  bool allowed = true;
  bool allowsWhenAsked = true;
  bool asked = false;
  int asks = 0;
  Object? settingsError;

  /// What the phone showed, oldest first.
  final shown = <LocalAlert>[];

  /// The nicknames people chose (#5386).
  ChatNicknames nicknames = ChatNicknames.none;

  static const _member = {ChatPermission.readMessages};

  late final unread = ChatUnreadController(
    listChannels: () async => channels,
    markRead: (channelId, messageId) => throw UnimplementedError(),
    markBranchRead: (rootId, messageId) => throw UnimplementedError(),
    currentUserId: () => 7,
    events: events.stream,
  );

  late final controller = ChatAlertsController(
    isSupported: () => supported,
    loadMySettings: () async => _answer(),
    updateMySettings: (change) async => settings = change(_answer()),
    listChannels: () async => channels,
    showAlert: (alert) async => shown.add(alert),
    areAllowed: () async => allowed,
    askPermission: () async {
      asks++;
      return allowed = allowsWhenAsked;
    },
    loadAsked: () async => asked,
    saveAsked: () async => asked = true,
    loadNicknames: () async => nicknames,
    unread: unread,
    events: () => events.stream,
    session: () => session,
    userId: () => 7,
    clock: () => DateTime(2026, 12, 22, 9),
  );

  Map<String, dynamic> _answer() {
    if (settingsError case final error?) throw error;
    return {...settings};
  }

  /// Sends the event for message [id] in [channelId] and lets it land.
  Future<void> receive(
    int channelId, {
    int author = 8,
    int id = 99,
    int? rootId,
  }) {
    events.add(
      FileEvent(
        kind: 'chat_message_created',
        path: '',
        data: {
          'channelId': channelId,
          'messageId': id,
          'rootId': ?rootId,
          'message': {
            'id': id,
            'channelId': channelId,
            'authorId': author,
            'ciphertext': 'AAAA',
          },
        },
      ),
    );
    return Future<void>.delayed(Duration.zero);
  }

  void dispose() {
    controller.dispose();
    unread.dispose();
    unawaited(events.close());
  }
}
