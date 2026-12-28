import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_channel_previews_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/models/chat_plan.dart';
import 'package:quark/models/chat_poll.dart';
import 'package:quark/services/chat_attachment_message.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/chat_config.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show ChatPermission, ChatVoiceItem;

/// The channel list's newest-message previews (#4675): fetched one message
/// per channel, opened on the device, kept current by events, and never
/// opened without a key.
void main() {
  final at = DateTime.utc(2026, 12, 14, 9);

  ChatMessage message(
    int id,
    int channelId,
    String text, {
    int? rootId,
    bool deleted = false,
  }) => ChatMessage(
    id: id,
    channelId: channelId,
    authorId: 2,
    keyVersion: 1,
    ciphertext: deleted ? null : utf8.encode(text),
    createdAt: at.add(Duration(minutes: id)),
    deletedAt: deleted ? at : null,
    rootId: rootId,
  );

  ChatChannel channel(int id, {int last = 0, bool reads = true}) => ChatChannel(
    id: id,
    name: 'c$id',
    permissions: {if (reads) ChatPermission.readMessages},
    lastMessageId: last,
    lastMessageAt: last == 0 ? null : at.add(Duration(minutes: last)),
  );

  Map<String, dynamic> json(ChatMessage m) => {
    'id': m.id,
    'channelId': m.channelId,
    'authorId': m.authorId,
    'keyVersion': m.keyVersion,
    'ciphertext': base64Encode(m.ciphertext!),
    'createdAt': m.createdAt.toIso8601String(),
    'rootId': ?m.rootId,
  };

  late Map<int, List<ChatMessage>> stored;
  late List<String> fetches;
  late List<int> keysAsked;
  late Set<int> keyless;
  late bool unlocked;
  late ChangeNotifier keys;
  late StreamController<FileEvent> events;

  ChatChannelPreviewsController build({
    Future<List<ChatMessage>> Function(
      int channelId, {
      int? before,
      int? limit,
    })?
    fetch,
  }) {
    final controller = ChatChannelPreviewsController(
      fetchMessages:
          fetch ??
          (channelId, {before, limit}) async {
            fetches.add('$channelId before=$before limit=$limit');
            final page = [
              for (final m in stored[channelId] ?? const <ChatMessage>[])
                if (before == null || m.id < before) m,
            ];
            return page.sublist(
              limit == null || page.length < limit ? 0 : page.length - limit,
            );
          },
      ensureKeys: (channelId) async {
        keysAsked.add(channelId);
        return false;
      },
      openMessage: (m) => keyless.contains(m.channelId) ? null : m.ciphertext,
      isUnlocked: () => unlocked,
      keyChanges: keys,
      events: events.stream,
    );
    addTearDown(controller.dispose);
    return controller;
  }

  setUp(() {
    stored = {
      1: [message(10, 1, 'older'), message(11, 1, '**Dinner** at six?')],
      2: [message(20, 2, 'hello')],
    };
    fetches = [];
    keysAsked = [];
    keyless = {};
    unlocked = true;
    keys = ChangeNotifier();
    events = StreamController.broadcast();
    addTearDown(events.close);
  });

  test('fetches the newest message once and opens it', () async {
    final controller = build();
    controller.setChannels([channel(1, last: 11), channel(2, last: 20)]);
    await pumpEventQueue();

    expect(fetches, ['1 before=12 limit=1', '2 before=21 limit=1']);
    expect(controller.previewOf(1), 'Dinner at six?');
    expect(controller.previewOf(2), 'hello');
    expect(controller.lastActivityOf(1), at.add(const Duration(minutes: 11)));

    // The same list again costs nothing.
    controller.setChannels([channel(1, last: 11), channel(2, last: 20)]);
    await pumpEventQueue();
    expect(fetches, hasLength(2));
  });

  test(
    'names nothing for a channel it does not read or that is empty',
    () async {
      final controller = build();
      controller.setChannels([channel(1, last: 11, reads: false), channel(3)]);
      await pumpEventQueue();

      expect(fetches, isEmpty);
      expect(controller.previewOf(1), isNull);
      expect(controller.lastActivityOf(1), isNull);
      expect(controller.lastActivityOf(3), isNull);
    },
  );

  test('shows the time but no text until the key lands', () async {
    keyless = {1};
    final controller = build();
    controller.setChannels([channel(1, last: 11)]);
    await pumpEventQueue();

    expect(controller.previewOf(1), isNull);
    expect(controller.lastActivityOf(1), isNotNull);
    expect(keysAsked, [1]);

    // Another key change asks no more of the Quark.
    keys.notifyListeners();
    expect(keysAsked, [1]);

    keyless = {};
    keys.notifyListeners();
    expect(controller.previewOf(1), 'Dinner at six?');
  });

  test('drops every line when chat locks and reopens them on unlock', () async {
    final controller = build();
    controller.setChannels([channel(1, last: 11)]);
    await pumpEventQueue();
    expect(controller.previewOf(1), isNotNull);

    unlocked = false;
    keys.notifyListeners();
    expect(controller.previewOf(1), isNull);
    expect(controller.lastActivityOf(1), isNotNull);

    unlocked = true;
    keys.notifyListeners();
    expect(controller.previewOf(1), 'Dinner at six?');
    expect(fetches, hasLength(1));
  });

  test('follows new, edited and deleted messages', () async {
    final controller = build();
    controller.setChannels([channel(1, last: 11)]);
    await pumpEventQueue();

    void hear(String kind, Map<String, Object?> data) =>
        events.add(FileEvent(kind: kind, path: '', data: data));

    // A new message replaces it without a request; a reply never does.
    hear('chat_message_created', {
      'channelId': 1,
      'message': json(message(12, 1, 'on my way')),
    });
    hear('chat_message_created', {
      'channelId': 1,
      'rootId': 12,
      'message': json(message(13, 1, 'a reply', rootId: 12)),
    });
    await pumpEventQueue();
    expect(controller.previewOf(1), 'on my way');
    expect(controller.lastActivityOf(1), at.add(const Duration(minutes: 12)));

    // An edit of an older message changes nothing; of this one, the text.
    hear('chat_message_edited', {
      'channelId': 1,
      'message': json(message(10, 1, 'older, edited')),
    });
    hear('chat_message_edited', {
      'channelId': 1,
      'message': json(message(12, 1, 'running late')),
    });
    await pumpEventQueue();
    expect(controller.previewOf(1), 'running late');

    // Deleting it falls back to the one before.
    stored[1] = [
      message(10, 1, 'older'),
      message(11, 1, 'Dinner at six?'),
      message(12, 1, '', deleted: true),
    ];
    hear('chat_message_deleted', {'channelId': 1, 'messageId': 12});
    await pumpEventQueue();
    expect(
      fetches.last,
      '1 before=null limit=${ChatConfig.channelPreviewLookBack}',
    );
    expect(controller.previewOf(1), 'Dinner at six?');
    expect(controller.lastActivityOf(1), at.add(const Duration(minutes: 11)));
    expect(fetches, hasLength(2));
  });

  test('keeps a message heard after the list was read', () async {
    final controller = build();
    controller.setChannels([channel(1, last: 11)]);
    await pumpEventQueue();
    events.add(
      FileEvent(
        kind: 'chat_message_created',
        path: '',
        data: {'channelId': 1, 'message': json(message(12, 1, 'newer'))},
      ),
    );
    await pumpEventQueue();

    controller.setChannels([channel(1, last: 11)]);
    await pumpEventQueue();
    expect(controller.previewOf(1), 'newer');
    expect(fetches, hasLength(1));
  });

  test('fetches a few channels at a time', () async {
    final waiting = <Completer<List<ChatMessage>>>[];
    final controller = build(
      fetch: (channelId, {before, limit}) {
        final done = Completer<List<ChatMessage>>();
        waiting.add(done);
        return done.future;
      },
    );
    controller.setChannels([
      for (var i = 1; i <= 10; i++) channel(i, last: i * 100),
    ]);
    expect(waiting, hasLength(ChatConfig.channelPreviewFetches));

    for (final done in waiting.toList()) {
      done.complete(const []);
    }
    await pumpEventQueue();
    expect(waiting, hasLength(ChatConfig.channelPreviewFetches * 2));
  });

  group('lineOf', () {
    String? line(Uint8List plain, {ChatPoll? poll}) =>
        ChatChannelPreviewsController.lineOf(
          plain,
          ChatMessage(
            id: 1,
            channelId: 1,
            authorId: 2,
            keyVersion: 1,
            ciphertext: plain,
            createdAt: at,
            poll: poll,
          ),
        );

    AttachmentDescriptor file(String name, {ChatVoiceItem? voice}) =>
        AttachmentDescriptor(
          id: 'a' * 64,
          key: Uint8List(32),
          nonce: Uint8List(16),
          name: name,
          mime: voice == null ? 'image/jpeg' : 'audio/mp4',
          size: 1,
          voice: voice,
        );

    test('puts text on one line without its Markdown', () {
      expect(line(utf8.encode('*so*\n\n- good')), 'so good');
    });

    test('names an event by its title (#5639)', () {
      final payload = ChatPollQuestion.forPlan(
        ChatPlan(
          eventId: 14,
          title: 'Picnic',
          start: DateTime.utc(2026, 11, 8, 21),
          end: DateTime.utc(2026, 11, 8, 23),
        ),
      ).toPayload();
      expect(
        line(utf8.encode(payload), poll: const ChatPoll()),
        'Event: Picnic',
      );
    });

    test('names a poll by its question', () {
      final payload = const ChatPollQuestion(
        prompt: 'Pizza or tacos?',
        options: ['Pizza', 'Tacos'],
      ).toPayload();
      expect(
        line(utf8.encode(payload), poll: const ChatPoll()),
        'Poll: Pizza or tacos?',
      );
    });

    test('names files sent without a caption', () {
      expect(line(encodeAttachmentMessage('', [file('lake.jpg')])), 'lake.jpg');
      expect(
        line(encodeAttachmentMessage('', [file('a.jpg'), file('b.jpg')])),
        'a.jpg and 1 more',
      );
      expect(line(encodeAttachmentMessage('look', [file('a.jpg')])), 'look');
    });

    test('calls a voice message that, not its file name (#5837)', () {
      const voice = ChatVoiceItem(duration: Duration(seconds: 3));
      expect(
        line(encodeAttachmentMessage('', [file('v.m4a', voice: voice)])),
        'Voice message',
      );
    });

    test('cuts a long message and shows nothing for an empty one', () {
      expect(
        line(utf8.encode('x' * 1000))!.length,
        ChatConfig.channelPreviewLength,
      );
      expect(line(utf8.encode('  ')), isNull);
    });
  });
}
