import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/chat_channel_keys_controller.dart';
import 'package:quark/controllers/chat_messages_controller.dart';
import 'package:quark/models/chat_link_preview.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/services/chat_attachment_message.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:sodium/sodium_sumo.dart';

import '../support/fake_chat.dart';

const _channel = 1;

/// One key, version 1, for channel [_channel].
class _Keys extends ChatChannelKeysController {
  _Keys(this.key);

  final SecureKey key;

  @override
  Future<bool> ensureKeys(int channelId) async => false;

  @override
  SecureKey? keyFor(int channelId, int version) =>
      channelId == _channel && version == 1 ? key : null;

  @override
  int currentVersion(int channelId) => 1;
}

/// Counts every HTTP client anything opens while messages are drawn, and
/// refuses it: the Quark is reached only through the fakes here.
class _NoNetwork extends HttpOverrides {
  final List<String> attempts = [];

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    attempts.add('HttpClient');
    throw StateError('a message on display reached the network');
  }
}

/// The rule link previews must keep (#4637): a device that only reads a
/// message never contacts the linked site. Displaying a message with a
/// preview, and one with a bare link, asks nothing of anything but the
/// Quark: no HTTP client is opened, and no preview is fetched.
void main() {
  late ChatCrypto crypto;
  setUpAll(() async => crypto = await ChatCrypto.load());

  // A 1x1 PNG, the preview's picture.
  final pixel = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
  );

  testWidgets('drawing a message with a preview, and one with a bare link, '
      'makes no request but to the Quark', (tester) async {
    final key = crypto.newChannelKey();
    addTearDown(key.dispose);
    ChatMessage sealed(int id, Uint8List plain) => ChatMessage(
      id: id,
      channelId: _channel,
      authorId: 7,
      keyVersion: 1,
      ciphertext: crypto.encrypt(
        plain,
        key,
        additionalData: crypto.messageAad(channelId: _channel, keyVersion: 1),
      ),
      createdAt: DateTime.utc(2026, 12, 1, 9, id),
    );
    final stored = [
      sealed(
        1,
        encodeAttachmentMessage(
          'read https://news.example.com/a',
          const [],
          preview: ChatLinkPreview(
            url: 'https://news.example.com/a',
            title: 'A headline',
            siteName: 'Example News',
            image: pixel,
          ),
        ),
      ),
      sealed(2, utf8.encode('bare https://bare.example.org/x')),
    ];

    final network = _NoNetwork();
    final quarkCalls = <String>[];
    final previewFetches = <Uri>[];
    final opened = <Uri>[];

    await HttpOverrides.runWithHttpOverrides(() async {
      // The reader's timeline, decrypting what the Quark stored.
      final timeline = ChatMessagesController(
        channelId: _channel,
        keys: _Keys(key),
        crypto: () => crypto,
        fetchMessages: (channelId, {before, after, limit}) async {
          quarkCalls.add('messages');
          return after == null ? stored : const [];
        },
        fetchEvents: (channelId, {after = 0}) async {
          quarkCalls.add('events');
          return const [];
        },
        events: const Stream.empty(),
        reconnects: const Stream.empty(),
      );
      await tester.runAsync(timeline.open);
      expect(timeline.error, isNull);

      // The page's controller, able to fetch previews for its own composer.
      final chat = FakeChat(
        fetchLinkPreview: (url) async {
          previewFetches.add(url);
          return null;
        },
      );
      chat.entries[_channel] = timeline.entries;
      chat.controller.select('general');
      await chat.controller.refresh();
      final items = chat.controller.messageItems;
      final byId = {for (final m in items) m.id: m};
      expect(byId['1']?.body, 'read https://news.example.com/a');
      expect(byId['1']?.linkPreview?.title, 'A headline');
      expect(byId['2']?.body, 'bare https://bare.example.org/x');
      expect(byId['2']?.linkPreview, isNull);

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(extensions: [QuarkTokens.light]),
          home: Scaffold(
            body: QuarkMessageList(messages: items, onOpenLink: opened.add),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('link_preview_1')), findsOneWidget);
      expect(find.text('Example News · news.example.com'), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
      chat.controller.dispose();
      timeline.dispose();
    }, network);

    expect(network.attempts, isEmpty);
    expect(previewFetches, isEmpty);
    expect(opened, isEmpty);
    expect(quarkCalls, isNotEmpty);
  });
}
