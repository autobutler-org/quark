import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/models/chat_link_preview.dart';
import 'package:quark/utils/chat_config.dart';

import '../support/fake_chat.dart';

/// The composer's link preview (#4637): the sender's device fetches it once
/// the address settles, the sender can take it off, and it goes with the
/// message without ever holding the send up.
void main() {
  tearDown(ChatController.clearSessionDrafts);

  final page = Uri.parse('https://example.com/a');
  const preview = ChatLinkPreview(
    url: 'https://example.com/a',
    title: 'An example',
    siteName: 'Example',
  );

  Future<FakeChat> open(
    WidgetTester tester,
    Future<ChatLinkPreview?> Function(Uri url) fetch,
  ) async {
    final chat = FakeChat(fetchLinkPreview: fetch);
    chat.controller.select('general');
    await chat.controller.refresh();
    return chat;
  }

  testWidgets('fetches once the address settles, and sends the card', (
    tester,
  ) async {
    final fetched = <Uri>[];
    final chat = await open(tester, (url) async {
      fetched.add(url);
      return preview;
    });
    final c = chat.controller;

    // Typing the address letter by letter fetches only the last.
    c.composerLinkChanged(Uri.parse('https://example.com/'));
    await tester.pump(ChatConfig.linkPreviewDebounce ~/ 2);
    c.composerLinkChanged(page);
    await tester.pump(ChatConfig.linkPreviewDebounce);
    expect(fetched, [page]);
    expect(c.composerLinkPreview?.title, 'An example');
    expect(c.composerLinkPreview?.url, page);

    await c.send('look at https://example.com/a');
    expect(chat.opened[1]!.sentPreviews.single?.title, 'An example');
    expect(c.composerLinkPreview, isNull);
    c.dispose();
  });

  testWidgets('the x takes it off, and the message goes as plain text', (
    tester,
  ) async {
    var fetches = 0;
    final chat = await open(tester, (url) async {
      fetches++;
      return preview;
    });
    final c = chat.controller;
    c.composerLinkChanged(page);
    await tester.pump(ChatConfig.linkPreviewDebounce);
    expect(c.composerLinkPreview, isNotNull);

    c.removeComposerLinkPreview();
    expect(c.composerLinkPreview, isNull);
    // Going away and coming back to the same address does not bring it back.
    c.composerLinkChanged(null);
    c.composerLinkChanged(page);
    await tester.pump(ChatConfig.linkPreviewDebounce);
    expect(c.composerLinkPreview, isNull);
    expect(fetches, 1);

    await c.send('look at https://example.com/a');
    expect(chat.opened[1]!.sentPreviews.single, isNull);
    c.dispose();
  });

  testWidgets('a fetch still out does not hold the send up', (tester) async {
    final slow = Completer<ChatLinkPreview?>();
    final chat = await open(tester, (url) => slow.future);
    final c = chat.controller;
    c.composerLinkChanged(page);
    await tester.pump(ChatConfig.linkPreviewDebounce);

    await c.send('look at https://example.com/a');
    expect(chat.opened[1]!.sent, ['look at https://example.com/a']);
    expect(chat.opened[1]!.sentPreviews.single, isNull);

    // Its answer, when it comes, is for a message already gone.
    slow.complete(preview);
    await tester.pump();
    expect(c.composerLinkPreview, isNull);
    c.dispose();
  });

  testWidgets('a failed fetch is no card and no error', (tester) async {
    final chat = await open(tester, (url) async => throw Exception('boom'));
    final c = chat.controller;
    c.composerLinkChanged(page);
    await tester.pump(ChatConfig.linkPreviewDebounce);
    expect(c.composerLinkPreview, isNull);
    expect(tester.takeException(), isNull);
    c.dispose();
  });

  testWidgets('a card for another address is not sent with the text', (
    tester,
  ) async {
    final chat = await open(tester, (url) async => preview);
    final c = chat.controller;
    c.composerLinkChanged(page);
    await tester.pump(ChatConfig.linkPreviewDebounce);

    await c.send('changed my mind: https://other.example/b');
    expect(chat.opened[1]!.sentPreviews.single, isNull);
    c.dispose();
  });

  testWidgets('where previews are not made, nothing is fetched', (
    tester,
  ) async {
    // FakeChat without a fetch is the web app: it makes none.
    final chat = FakeChat();
    chat.controller.select('general');
    await chat.controller.refresh();
    chat.controller.composerLinkChanged(page);
    await tester.pump(ChatConfig.linkPreviewDebounce * 2);
    expect(chat.controller.composerLinkPreview, isNull);
    chat.controller.dispose();
  });
}
