import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_alerts_controller.dart';
import 'package:quark/controllers/calendar_alerts_controller.dart';
import 'package:quark/controllers/morning_summary_controller.dart';
import 'package:quark/models/chat_alert_choices.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_nicknames.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark_widgets/quark_widgets.dart' show ChatPermission;

import '../support/fake_chat_alerts.dart';

const _member = {ChatPermission.readMessages};

/// Alerts for new chat messages while the app is open (#2427).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeChatAlerts fake;
  late ChatAlertsController alerts;

  setUp(() {
    fake = FakeChatAlerts();
    alerts = fake.controller;
  });

  tearDown(() => fake.dispose());

  Future<void> receive(
    int channelId, {
    int author = 8,
    int id = 99,
    int? rootId,
    String text = 'hello',
    String kind = 'chat_message_created',
  }) async {
    await fake.receive(
      channelId,
      author: author,
      id: id,
      rootId: rootId,
      text: text,
      kind: kind,
    );
    await pumpEventQueue();
  }

  test('names the channel, links to it, and carries nothing of the '
      'message', () async {
    await alerts.start();
    await receive(2);

    final alert = fake.shown.single;
    expect(alert.title, 'New message in #family');
    expect(alert.body, isEmpty);
    expect(alert.link, 'quark://app/chat/2');
  });

  test('a direct message names the other person', () async {
    fake.channels = const [
      ChatChannel(
        id: 5,
        name: '',
        kind: ChatChannel.directKind,
        permissions: _member,
        members: [
          ChatMemberUser(id: 7, username: 'ada'),
          ChatMemberUser(id: 8, username: 'sam'),
        ],
      ),
    ];
    await alerts.start();
    await receive(5);

    expect(fake.shown.single.title, 'New message from sam');

    // #5386: by the nickname they chose, once they have.
    fake.nicknames = ChatNicknames([
      (userId: 8, username: 'sam', nickname: 'Sammy'),
    ]);
    await receive(5, id: 100);
    expect(fake.shown.last.title, 'New message from Sammy');
  });

  test('says where the messages are, and never who wrote to a group', () {
    ChatChannel direct(List<int> others) => ChatChannel(
      id: 5,
      name: '',
      kind: ChatChannel.directKind,
      members: [
        const ChatMemberUser(id: 7, username: 'me'),
        for (final id in others)
          ChatMemberUser(id: id, username: const ['ada', 'ben', 'cy'][id - 1]),
      ],
    );
    String title(ChatChannel channel) => ChatAlertsController.alertFor(
      channel,
      me: 7,
      at: DateTime.utc(2026),
    ).title;

    expect(
      title(
        const ChatChannel(
          id: 2,
          name: 'family',
          unreadCount: 1,
          branchUnreadCount: 1,
        ),
      ),
      'New messages in #family',
    );
    expect(title(direct([1])), 'New message from ada');
    expect(title(direct([1, 2])), 'New message in your chat with ada and ben');
    expect(
      title(direct([1, 2, 3])),
      'New message in your chat with ada, ben, and cy',
    );
    expect(title(direct([])), 'New direct message');
  });

  test('one alert per channel, apart from every other alert\'s id', () async {
    await alerts.start();
    await receive(2, id: 99);
    await receive(2, id: 100);
    await receive(1, id: 101);

    final ids = [for (final a in fake.shown) a.id];
    expect(ids[0], ids[1]);
    expect(ids[2], isNot(ids[0]));
    expect(ids[0], lessThan(1 << 31));
    expect(
      ChatAlertsController.idBase,
      greaterThan(
        MorningSummaryController.idBase + CalendarAlertsController.maxAlerts,
      ),
    );
  });

  test('no alert for the account\'s own message', () async {
    await alerts.start();
    await receive(2, author: 7);
    expect(fake.shown, isEmpty);
  });

  test('in an anonymous channel the account is its pseudonym', () async {
    fake.channels = const [
      ChatChannel(
        id: 3,
        name: 'secret',
        anonymous: true,
        selfId: 70,
        permissions: _member,
      ),
    ];
    await alerts.start();
    await receive(3, author: 70);
    expect(fake.shown, isEmpty);
    await receive(3, author: 7);
    expect(fake.shown, hasLength(1));
  });

  test('no alert for the channel on screen', () async {
    await alerts.start();
    fake.unread.setViewing(2, focused: true);
    await receive(2);
    expect(fake.shown, isEmpty);

    fake.unread.setViewing(2, focused: false);
    await receive(2, id: 100);
    expect(fake.shown, hasLength(1));
  });

  test('no alert for a message already read on another device', () async {
    fake.channels = const [
      ChatChannel(
        id: 2,
        name: 'family',
        lastReadMessageId: 99,
        permissions: _member,
      ),
    ];
    await alerts.start();
    await receive(2, id: 99);
    expect(fake.shown, isEmpty);
  });

  test('a reply alerts only in a side conversation the account is involved '
      'in', () async {
    await alerts.start();
    await receive(2, rootId: 40);
    expect(fake.shown, isEmpty);

    fake.channels = const [
      ChatChannel(
        id: 2,
        name: 'family',
        branchUnreadCount: 1,
        permissions: _member,
      ),
    ];
    await receive(2, id: 100, rootId: 41);
    expect(fake.shown, hasLength(1));
  });

  test('a muted channel is quiet, and the others are not', () async {
    await alerts.start();
    await alerts.setLevel(2, ChatAlertLevel.muted);
    expect(alerts.isMuted(2), isTrue);
    expect(fake.settings, {
      'themeColor': 'teal',
      'mutedChatChannels': [2],
    });

    await receive(2);
    expect(fake.shown, isEmpty);
    await receive(1);
    expect(fake.shown.single.title, 'New message in #general');

    await alerts.setLevel(2, ChatAlertLevel.all);
    expect(fake.settings, {'themeColor': 'teal'});
    await receive(2, id: 100);
    expect(fake.shown, hasLength(2));
  });

  test('muting drops channels the account is no longer in', () async {
    fake.settings['mutedChatChannels'] = [1, 404];
    await alerts.start();
    await alerts.setLevel(2, ChatAlertLevel.muted);
    expect(fake.settings['mutedChatChannels'], [1, 2]);
  });

  test('a mute that will not save throws and changes nothing', () async {
    await alerts.start();
    fake.settingsError = Exception('offline');
    await expectLater(
      alerts.setLevel(2, ChatAlertLevel.muted),
      throwsException,
    );
    expect(alerts.isMuted(2), isFalse);
  });

  // #5629: a mention is inside the encrypted text, so the device opens the
  // message to find it.
  group('a channel on mentions only', () {
    setUp(() async {
      fake.settings['mentionsOnlyChatChannels'] = [2];
      await alerts.start();
    });

    test('alerts for a mention, without the message\'s text', () async {
      await receive(2, text: 'dinner at 7');
      await receive(2, text: 'ask @sam', id: 100);
      expect(fake.shown, isEmpty);

      await receive(2, text: 'secret, @Ada', id: 101);
      final alert = fake.shown.single;
      expect(alert.title, 'You were mentioned in #family');
      expect(alert.body, isEmpty);
      expect(alert.link, 'quark://app/chat/2');
    });

    test('leaves the other channels at all messages, unopened', () async {
      await receive(1, text: 'hi @ada');
      expect(fake.shown.single.title, 'New message in #general');
      expect(fake.opens, 0);
    });

    test('@everyone counts only from someone allowed to use it', () async {
      await receive(2, text: '@everyone');
      expect(fake.shown, isEmpty);

      fake.members = const [
        ChatMember(userId: 7, name: 'ada', permissions: _member),
        ChatMember(
          userId: 8,
          name: 'sam',
          permissions: {..._member, ChatPermission.mentionEveryone},
        ),
      ];
      await receive(2, text: '@everyone', id: 100);
      expect(fake.shown, hasLength(1));
    });

    test('a message that cannot be opened raises none', () async {
      fake.hasKey = false;
      await receive(2, text: '@ada');
      fake
        ..hasKey = true
        ..unlocked = false;
      await receive(2, text: '@ada', id: 100);
      expect(fake.shown, isEmpty);

      // Nor does an event that is not a message at all.
      fake.unlocked = true;
      fake.events.add(
        const FileEvent(
          kind: 'chat_message_created',
          path: '',
          data: {
            'channelId': 2,
            'messageId': 101,
            'message': {'id': 101, 'ciphertext': 5},
          },
        ),
      );
      await pumpEventQueue();
      expect(fake.shown, isEmpty);
    });

    test('an edit that adds a mention raises none', () async {
      await receive(2, text: 'hello');
      await receive(2, text: 'hello @ada', kind: 'chat_message_edited');
      expect(fake.shown, isEmpty);
    });

    test('Do Not Disturb silences it, and so does Muted, which an older app '
        'may have added', () async {
      fake.settings['chatDoNotDisturb'] = true;
      await receive(2, text: '@ada');
      fake.settings
        ..remove('chatDoNotDisturb')
        ..['mutedChatChannels'] = [2];
      await receive(2, text: '@ada', id: 100);
      expect(fake.shown, isEmpty);
      expect(fake.opens, 0);
      expect(alerts.levelOf(2), ChatAlertLevel.muted);
    });

    test('in an anonymous channel it is the alias that is found', () async {
      ChatChannel secret({int? selfId}) => ChatChannel(
        id: 2,
        name: 'secret',
        anonymous: true,
        selfId: selfId,
        permissions: _member,
      );
      fake
        ..channels = [secret(selfId: -70)]
        ..members = const [
          ChatMember(
            userId: 7,
            pseudonymId: -70,
            name: 'ada',
            alias: 'Heron',
            permissions: _member,
          ),
        ];
      await receive(2, author: -80, text: '@ada');
      expect(fake.shown, isEmpty);
      await receive(2, author: -80, text: '@Heron', id: 100);
      expect(fake.shown.single.title, 'You were mentioned in #secret');

      // Without its pseudonym the account is not looked up by its own id.
      fake.channels = [secret()];
      await receive(2, author: -80, text: '@Heron', id: 101);
      expect(fake.shown, hasLength(1));
    });
  });

  test('a direct message has no mentions-only level', () async {
    fake
      ..settings['mentionsOnlyChatChannels'] = [5]
      ..channels = const [
        ChatChannel(
          id: 5,
          name: '',
          kind: ChatChannel.directKind,
          permissions: _member,
        ),
      ];
    await alerts.start();
    await receive(5);
    expect(fake.shown.single.title, 'New direct message');
  });

  test('each level is stored on its own, beside the other settings', () async {
    await alerts.start();
    await alerts.setLevel(2, ChatAlertLevel.mentions);
    expect(alerts.levelOf(2), ChatAlertLevel.mentions);
    expect(fake.settings, {
      'themeColor': 'teal',
      'mentionsOnlyChatChannels': [2],
    });

    await alerts.setLevel(2, ChatAlertLevel.muted);
    expect(fake.settings, {
      'themeColor': 'teal',
      'mutedChatChannels': [2],
    });

    await alerts.setLevel(2, ChatAlertLevel.all);
    expect(fake.settings, {'themeColor': 'teal'});
  });

  test('a level stored in a way this app cannot read is all messages', () {
    for (final odd in [
      'loud',
      {'2': 'whisper'},
      ['2'],
      null,
    ]) {
      final choices = ChatAlertChoices.fromSettings({
        'mentionsOnlyChatChannels': odd,
        'mutedChatChannels': odd,
      });
      expect(choices.levelOf(2), ChatAlertLevel.all, reason: '$odd');
    }
  });

  test('a failed read never saves over the stored levels', () async {
    fake
      ..settings['mentionsOnlyChatChannels'] = [1]
      ..settingsError = Exception('offline');
    await alerts.start();
    expect(alerts.hasLoaded, isFalse);
    await expectLater(
      alerts.setLevel(2, ChatAlertLevel.mentions),
      throwsException,
    );
    expect(fake.settings['mentionsOnlyChatChannels'], [1]);
  });

  test('Do Not Disturb stops every channel', () async {
    await alerts.start();
    await alerts.setDoNotDisturb(true);
    expect(fake.settings['chatDoNotDisturb'], isTrue);
    await receive(1);
    await receive(2);
    expect(fake.shown, isEmpty);

    await alerts.setDoNotDisturb(false);
    expect(fake.settings, {'themeColor': 'teal'});
    await receive(2, id: 100);
    expect(fake.shown, hasLength(1));
  });

  test('with names hidden an alert names no channel or person', () async {
    await alerts.start();
    await alerts.setHideNames(true);
    expect(fake.settings['chatAlertsHideNames'], isTrue);
    await receive(2);
    expect(fake.shown.single.title, 'You have chat updates');
    expect(fake.shown.single.body, isEmpty);

    // The two switches leave each other alone.
    await alerts.setDoNotDisturb(true);
    await alerts.setDoNotDisturb(false);
    expect(alerts.hideNames, isTrue);

    await alerts.setHideNames(false);
    expect(fake.settings, {'themeColor': 'teal'});
    await receive(2, id: 100);
    expect(fake.shown.last.title, 'New message in #family');
  });

  test('Do Not Disturb goes back when it will not save', () async {
    await alerts.start();
    fake.settingsError = Exception('offline');
    await alerts.setDoNotDisturb(true);
    expect(alerts.doNotDisturb, isFalse);
    expect(alerts.isSaving, isFalse);
    expect(alerts.error, isNotNull);
    expect(alerts.error, isNot(contains('offline')));
  });

  test('a choice made on another device holds for the next message', () async {
    await alerts.start();
    fake.settings['chatDoNotDisturb'] = true;
    await receive(2);
    expect(fake.shown, isEmpty);
    expect(alerts.doNotDisturb, isTrue);
  });

  test('no alert while the account\'s choices cannot be read', () async {
    await alerts.start();
    fake.settingsError = Exception('offline');
    await receive(2);
    expect(fake.shown, isEmpty);
  });

  test('other events, and a dropped socket, alert nothing', () async {
    await alerts.start();
    for (final kind in ['resync', 'chat_message_edited']) {
      fake.events.add(
        FileEvent(kind: kind, path: '', data: const {'channelId': 2}),
      );
    }
    await pumpEventQueue();
    expect(fake.shown, isEmpty);
  });

  test('nothing off iOS and Android, signed out, or not allowed', () async {
    fake.supported = false;
    await alerts.start();
    await receive(2);
    expect(fake.shown, isEmpty);
    expect(alerts.shouldAsk, isFalse);

    fake
      ..supported = true
      ..allowed = false;
    await alerts.start();
    await receive(2);
    expect(fake.shown, isEmpty);
    expect(alerts.shouldAsk, isTrue);

    await alerts.requestPermission();
    fake.session.value = null;
    await receive(2);
    expect(fake.shown, isEmpty);
  });

  test('signing in as someone else forgets the last account\'s '
      'choices', () async {
    fake.settings = {
      'chatDoNotDisturb': true,
      'mutedChatChannels': [2],
    };
    await alerts.start();
    expect(alerts.doNotDisturb, isTrue);

    fake.settings = {};
    fake.session.value = 'other';
    expect(alerts.doNotDisturb, isFalse);
    expect(alerts.isMuted(2), isFalse);
    await pumpEventQueue();
    expect(alerts.hasLoaded, isTrue);
  });

  test('a refusal is remembered as blocked until the phone allows '
      'alerts', () async {
    fake
      ..allowed = false
      ..allowsWhenAsked = false;
    await alerts.start();
    expect(alerts.isBlocked, isFalse);

    expect(await alerts.requestPermission(), isFalse);
    expect(alerts.isBlocked, isTrue);
    expect(alerts.shouldAsk, isFalse);
    expect(fake.asked, isTrue);

    fake.allowsWhenAsked = true;
    expect(await alerts.requestPermission(), isTrue);
    expect(alerts.isBlocked, isFalse);
  });
}
