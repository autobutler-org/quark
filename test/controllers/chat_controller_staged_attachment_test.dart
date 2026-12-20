import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_chat.dart';

/// A picked file waits in the composer until send (#5198): staged per
/// channel, sent once with the text as its caption, kept when the send fails.
void main() {
  tearDown(ChatController.clearSessionDrafts);

  final bytes = Uint8List.fromList([1, 2, 3]);

  Future<FakeChat> openGeneral() async {
    final chat = FakeChat();
    chat.controller.select('general');
    await chat.controller.refresh();
    return chat;
  }

  test('staging sends nothing and shows the file', () async {
    final chat = await openGeneral();
    final c = chat.controller;

    c.stageAttachment(1, name: 'cat.png', mime: 'image/png', bytes: bytes);

    expect(chat.opened[1]!.sentAttachments, isEmpty);
    expect(c.stagedAttachmentFor(1)!.bytes, bytes);
    expect(
      c.stagedAttachmentItem(1),
      const ChatAttachmentItem(
        id: 'staged',
        name: 'cat.png',
        mime: 'image/png',
        size: 3,
        kind: ChatAttachmentKind.image,
      ),
    );
    c.dispose();
  });

  test('send posts it once with the text as caption and clears both', () async {
    final chat = await openGeneral();
    final c = chat.controller;
    c.stageAttachment(1, name: 'cat.png', mime: 'image/png', bytes: bytes);
    c.setDraft(1, 'look');

    final error = await c.sendStagedAttachment('look');

    expect(error, isNull);
    expect(chat.opened[1]!.sentAttachments, ['cat.png|look']);
    expect(chat.opened[1]!.sent, isEmpty);
    expect(c.stagedAttachmentFor(1), isNull);
    expect(c.draftFor(1), isEmpty);
    c.dispose();
  });

  test('a failed send keeps the file and the text', () async {
    final chat = await openGeneral();
    final c = chat.controller;
    chat.opened[1]!.onSendAttachment = () async =>
        throw const MessageException('That file is too large.');
    c.stageAttachment(1, name: 'cat.png', mime: 'image/png', bytes: bytes);

    final error = await c.sendStagedAttachment('look');

    expect(error, isA<MessageException>());
    expect(c.stagedAttachmentFor(1)!.name, 'cat.png');
    expect(c.draftFor(1), 'look');
    c.dispose();
  });

  test('is per channel and removing it keeps the draft', () async {
    final chat = await openGeneral();
    final c = chat.controller;
    c.stageAttachment(1, name: 'cat.png', mime: 'image/png', bytes: bytes);
    c.setDraft(1, 'look');

    c.select('random');
    await c.refresh();
    expect(c.stagedAttachmentFor(2), isNull);
    c.select('general');
    await c.refresh();
    expect(c.stagedAttachmentFor(1)!.name, 'cat.png');

    c.clearStagedAttachment(1);
    expect(c.stagedAttachmentFor(1), isNull);
    expect(c.draftFor(1), 'look');
    expect(chat.opened[1]!.sentAttachments, isEmpty);
    c.dispose();
  });

  test('the file stays, marked sending, while it uploads', () async {
    final chat = await openGeneral();
    final c = chat.controller;
    final upload = Completer<void>();
    chat.opened[1]!.onSendAttachment = () => upload.future;
    c.stageAttachment(1, name: 'cat.png', mime: 'image/png', bytes: bytes);

    final first = c.sendStagedAttachment('look');
    expect(c.isSendingAttachment(1), isTrue);
    expect(c.stagedAttachmentFor(1)!.name, 'cat.png');
    // A second press while it uploads sends nothing and is no failure.
    expect(await c.sendStagedAttachment('look'), isNull);
    c.clearStagedAttachment(1);
    expect(c.stagedAttachmentFor(1)!.name, 'cat.png');

    upload.complete();
    expect(await first, isNull);
    expect(chat.opened[1]!.sentAttachments, ['cat.png|look']);
    expect(c.isSendingAttachment(1), isFalse);
    expect(c.stagedAttachmentFor(1), isNull);
    c.dispose();
  });

  test('a failed send keeps text typed while it uploaded', () async {
    final chat = await openGeneral();
    final c = chat.controller;
    final upload = Completer<void>();
    chat.opened[1]!.onSendAttachment = () => upload.future;
    c.stageAttachment(1, name: 'cat.png', mime: 'image/png', bytes: bytes);

    final sending = c.sendStagedAttachment('look');
    c.setDraft(1, 'also this');
    upload.completeError(const MessageException('That file is too large.'));

    expect(await sending, isA<MessageException>());
    expect(c.draftFor(1), 'look\nalso this');
    expect(c.stagedAttachmentFor(1)!.name, 'cat.png');
    expect(c.isSendingAttachment(1), isFalse);
    c.dispose();
  });
}
