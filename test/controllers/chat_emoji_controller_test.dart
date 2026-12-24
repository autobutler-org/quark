import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/events_service.dart';

import '../support/fake_chat_emoji.dart';

/// The household emoji kept on this device (#5366): the whole set comes down
/// ahead of time, and one Quark's never shows on another.
void main() {
  late FakeChatEmoji quark;

  setUp(() => quark = FakeChatEmoji({'grandma': 1, 'our-dog': 1}));
  tearDown(() => quark.dispose());

  Iterable<String> names() => quark.controller.emoji.keys;

  test('downloads the whole set up front', () async {
    expect(quark.controller.isSupported, isFalse);

    await quark.controller.refresh();

    expect(quark.requests, ['list', 'read grandma 1', 'read our-dog 1']);
    expect(names(), ['grandma', 'our-dog']);
    expect(quark.controller.isSupported, isTrue);
  });

  test('reading the set asks the Quark for nothing', () async {
    await quark.controller.refresh();
    quark.requests.clear();

    quark.controller.emoji['our-dog'];
    quark.controller.emoji['never-heard-of'];
    quark.controller.isTaken('our-dog');
    await pumpEventQueue();

    expect(quark.requests, isEmpty);
  });

  test('a refresh downloads only what is new or changed', () async {
    await quark.controller.refresh();
    final kept = quark.controller.emoji['grandma'];
    quark
      ..requests.clear()
      ..emoji = {'grandma': 1, 'new-cat': 5, 'our-dog': 2};

    await quark.controller.refresh();

    expect(quark.requests, ['list', 'read new-cat 5', 'read our-dog 2']);
    expect(names(), ['grandma', 'new-cat', 'our-dog']);
    expect(quark.controller.emoji['grandma'], same(kept));
  });

  test('a Quark without household emoji has none, and no Add', () async {
    quark.emoji = null;

    await quark.controller.refresh();

    expect(names(), isEmpty);
    expect(quark.controller.isSupported, isFalse);
  });

  test('a picture that fails is left out and tried again', () async {
    quark.broken.add('grandma');
    await quark.controller.refresh();
    expect(names(), ['our-dog']);
    expect(quark.controller.isTaken('grandma'), isTrue);

    quark
      ..broken.clear()
      ..requests.clear();
    await quark.controller.refresh();
    expect(quark.requests, ['list', 'read grandma 1']);
    expect(names(), ['grandma', 'our-dog']);
  });

  test('a list that fails keeps what was there', () async {
    await quark.controller.refresh();
    quark.listError = Exception('offline');

    await quark.controller.refresh();

    expect(names(), ['grandma', 'our-dog']);
    expect(quark.controller.isSupported, isTrue);
  });

  for (final kind in ['chat_emoji_changed', 'resync']) {
    test('$kind reads the set again', () async {
      await quark.controller.refresh();
      quark.emoji = {'our-dog': 1};

      quark.events.add(FileEvent(kind: kind, path: ''));
      await pumpEventQueue();

      expect(names(), ['our-dog']);
    });
  }

  test('any other event does not', () async {
    await quark.controller.refresh();
    quark.requests.clear();

    quark.events.add(const FileEvent(kind: 'chat_message_created', path: ''));
    await pumpEventQueue();

    expect(quark.requests, isEmpty);
  });

  test('a change during a refresh is not missed', () async {
    quark.gate = Completer();
    final first = quark.controller.refresh();
    await pumpEventQueue();
    quark.emoji = {'our-dog': 1};
    final second = quark.controller.refresh();
    quark.gate!.complete();
    await Future.wait([first, second]);

    expect(names(), ['our-dog']);
  });

  test("another Quark's emoji never show", () async {
    await quark.controller.refresh();
    quark.emoji = {'their-cat': 1};
    quark.gate = Completer();

    quark.account.value = 'cabin';
    expect(names(), isEmpty);
    expect(quark.controller.isTaken('our-dog'), isFalse);

    quark.gate!.complete();
    await pumpEventQueue();
    expect(names(), ['their-cat']);
  });

  test('an answer from the Quark just left is dropped', () async {
    quark.gate = Completer();
    unawaited(quark.controller.refresh());
    await pumpEventQueue();
    expect(quark.requests, ['list']);

    quark
      ..emoji = {'their-cat': 1}
      ..account.value = 'cabin';
    quark.gate!.complete();
    await pumpEventQueue();

    expect(quark.requests, ['list', 'list', 'read their-cat 1']);
    expect(names(), ['their-cat']);
  });

  test('signing out forgets them and asks for nothing', () async {
    await quark.controller.refresh();
    quark.requests.clear();

    quark.account.value = null;
    await quark.controller.refresh();

    expect(names(), isEmpty);
    expect(quark.controller.isSupported, isFalse);
    expect(quark.requests, isEmpty);

    quark.account.value = 'home';
    await pumpEventQueue();
    expect(names(), ['grandma', 'our-dog']);
  });

  test('adding one puts it in the set', () async {
    await quark.controller.refresh();

    await quark.controller.add('new-cat', bytes: emojiPng, filename: 'cat.png');

    expect(names(), contains('new-cat'));
  });

  test('a refused add or remove reaches the caller', () async {
    await quark.controller.refresh();
    quark
      ..addError = Exception('no')
      ..removeError = Exception('no');

    await expectLater(
      quark.controller.add('new-cat', bytes: emojiPng, filename: 'cat.png'),
      throwsException,
    );
    await expectLater(quark.controller.remove('our-dog'), throwsException);
    expect(names(), ['grandma', 'our-dog']);
  });

  test('removing one takes it out at once', () async {
    await quark.controller.refresh();
    quark.listError = Exception('offline');

    await quark.controller.remove('our-dog');

    expect(names(), ['grandma']);
  });
}
