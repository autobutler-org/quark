import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/chat_nicknames.dart';
import 'package:quark/services/events_service.dart';

import '../support/fake_chat_nicknames.dart';

/// Everyone's chat nickname kept on this device (#5386): current without a
/// reload, and one Quark's never showing on another.
void main() {
  late FakeChatNicknames quark;

  setUp(() => quark = FakeChatNicknames({7: 'Annie', 8: 'Bobby'}));
  tearDown(() => quark.dispose());

  test('reads them once asked to, and load asks only once', () async {
    expect(quark.controller.isSupported, isFalse);
    expect(quark.controller.nicknames, same(ChatNicknames.none));

    await quark.controller.load();
    await quark.controller.load();

    expect(quark.requests, ['list']);
    expect(quark.controller.isSupported, isTrue);
    expect(quark.controller.mine, 'Annie');
    expect(quark.controller.nicknames.of(8), 'Bobby');
  });

  test('a Quark without nicknames has none, and none can be set', () async {
    quark.nicknames = null;
    await quark.controller.load();
    expect(quark.controller.isSupported, isFalse);
    expect(quark.controller.nicknames.of(8), isNull);
  });

  for (final kind in ['chat_nicknames_changed', 'resync']) {
    test('$kind reads them again', () async {
      await quark.controller.refresh();
      quark.nicknames = {8: 'Rob'};
      var told = 0;
      quark.controller.addListener(() => told++);

      quark.events.add(FileEvent(kind: kind, path: ''));
      await pumpEventQueue();

      expect(quark.controller.nicknames.of(8), 'Rob');
      expect(quark.controller.mine, isNull);
      expect(told, 1);
    });
  }

  test('any other event does not', () async {
    await quark.controller.refresh();
    quark.events.add(const FileEvent(kind: 'chat_message_created', path: ''));
    await pumpEventQueue();
    expect(quark.requests, ['list']);
  });

  test('a refresh that fails keeps what was there', () async {
    await quark.controller.refresh();
    quark.error = Exception('offline');
    await quark.controller.refresh();
    expect(quark.controller.mine, 'Annie');
  });

  test('a change during a refresh is not missed', () async {
    quark.gate = Completer();
    final first = quark.controller.refresh();
    await pumpEventQueue();
    quark.nicknames = {8: 'Rob'};
    final second = quark.controller.refresh();
    quark.gate!.complete();
    await Future.wait([first, second]);
    expect(quark.controller.nicknames.of(8), 'Rob');
  });

  test("another Quark's never show, nor anyone's signed out", () async {
    await quark.controller.refresh();
    quark.nicknames = {8: 'Cabin Bob'};
    quark.gate = Completer();

    quark.account.value = 'cabin';
    expect(quark.controller.nicknames.of(8), isNull);
    quark.gate!.complete();
    await pumpEventQueue();
    expect(quark.controller.nicknames.of(8), 'Cabin Bob');

    quark.account.value = null;
    expect(quark.controller.nicknames.of(8), isNull);
  });

  test('sets and clears one, and passes a refusal on', () async {
    await quark.controller.setMine('Ada L');
    expect(quark.controller.mine, 'Ada L');
    await quark.controller.setMine('');
    expect(quark.controller.mine, isNull);
    await quark.controller.clear(8);
    expect(quark.controller.nicknames.of(8), isNull);

    quark.error = Exception('no');
    await expectLater(quark.controller.setMine('x'), throwsException);
    await expectLater(quark.controller.clear(8), throwsException);
  });
}
