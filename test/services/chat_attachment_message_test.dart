import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/chat_link_preview.dart';
import 'package:quark/models/chat_poll.dart';
import 'package:quark/services/chat_attachment_message.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/chat_messages_service.dart';
import 'package:quark/utils/chat_config.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:sodium/sodium.dart';

/// Real libsodium, same as [chat_attachment_crypto_test.dart].
void main() {
  late ChatCrypto crypto;

  setUpAll(() async => crypto = await ChatCrypto.load());

  const channelId = 9;
  const keyVersion = 3;

  SecureKey channelKey() {
    final key = crypto.newChannelKey();
    addTearDown(key.dispose);
    return key;
  }

  Uint8List decrypt(Uint8List ciphertext, SecureKey key) => crypto.decrypt(
    ciphertext,
    key,
    additionalData: crypto.messageAad(
      channelId: channelId,
      keyVersion: keyVersion,
    ),
  );

  test('a text message still decrypts as text', () async {
    final key = channelKey();
    const text = 'hello from chat';
    final ciphertext = crypto.encrypt(
      Uint8List.fromList(utf8.encode(text)),
      key,
      additionalData: crypto.messageAad(channelId: 4, keyVersion: 1),
    );
    final plain = crypto.decrypt(
      ciphertext,
      key,
      additionalData: crypto.messageAad(channelId: 4, keyVersion: 1),
    );

    expect(utf8.decode(plain), text);
    expect(decodeAttachmentMessage(plain), isNull);
    expect(
      decodeAttachmentMessage(
        Uint8List.fromList(utf8.encode('{"v":1,"text":"no files"}')),
      ),
      isNull,
    );

    final opened = await openAttachmentMessage(
      crypto: crypto,
      channelId: 4,
      keyVersion: 1,
      channelKey: key,
      ciphertext: ciphertext,
    );
    expect(opened.text, text);
    expect(opened.attachments, isEmpty);
  });

  test('a small file round-trips through the message', () async {
    final key = channelKey();
    final plain = Uint8List.fromList([1, 2, 3, 4, 5]);
    final thumbnail = Uint8List.fromList([9, 8, 7]);
    final prepared = await prepareAttachmentMessage(
      crypto: crypto,
      channelId: channelId,
      keyVersion: keyVersion,
      channelKey: key,
      text: 'see attached',
      files: [
        AttachmentPlaintext(
          name: 'photo.jpg',
          mime: 'image/jpeg',
          bytes: plain,
          thumbnail: thumbnail,
        ),
      ],
    );

    expect(prepared.attachmentIds.single, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(prepared.sealedBytes.single, isNot(plain));

    final message = decrypt(prepared.ciphertext, key);
    expect(message.length, lessThanOrEqualTo(chatAttachmentPlaintextMaxBytes));
    expect(
      prepared.ciphertext.length,
      message.length + ChatConfig.ciphertextOverheadBytes,
    );
    final decoded = decodeAttachmentMessage(message);
    expect(decoded, isNotNull);
    final described = decoded!.attachments.single;
    expect(decoded.text, 'see attached');
    expect(described.name, 'photo.jpg');
    expect(described.mime, 'image/jpeg');
    expect(described.size, plain.length);
    expect(described.key, hasLength(32));
    expect(described.nonce, hasLength(16));
    expect(described.thumbnail, thumbnail);
    expect(described.id, prepared.attachmentIds.single);

    final opened = await openAttachmentMessage(
      crypto: crypto,
      channelId: channelId,
      keyVersion: keyVersion,
      channelKey: key,
      ciphertext: prepared.ciphertext,
      sealedBytes: prepared.sealedBytes,
    );
    expect(opened.text, 'see attached');
    expect(opened.attachments.single.bytes, plain);
    expect(opened.attachments.single.descriptor.key, described.key);
  });

  group('picture size (#5836)', () {
    AttachmentDescriptor file({int? width, int? height}) =>
        AttachmentDescriptor(
          id: 'a' * 64,
          key: Uint8List(32),
          nonce: Uint8List(16),
          name: 'beach.jpg',
          mime: 'image/jpeg',
          size: 5,
          width: width,
          height: height,
        );

    Map<String, dynamic> jsonOf(Uint8List plain) =>
        jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;

    test('travels as two extra fields an older app ignores', () {
      final plain = encodeAttachmentMessage('hi', [
        file(width: 3000, height: 4000),
      ]);
      final decoded = decodeAttachmentMessage(plain)!.attachments.single;
      expect((decoded.width, decoded.height), (3000, 4000));

      // Without them it is byte for byte what an older app writes and reads.
      final json = jsonOf(plain);
      final item = (json['attachments'] as List).single as Map
        ..remove('width')
        ..remove('height');
      expect(item, hasLength(6));
      expect(json, jsonOf(encodeAttachmentMessage('hi', [file()])));
    });

    test('a sealed message carries it', () async {
      final key = channelKey();
      final prepared = await prepareAttachmentMessage(
        crypto: crypto,
        channelId: channelId,
        keyVersion: keyVersion,
        channelKey: key,
        files: [
          AttachmentPlaintext(
            name: 'beach.jpg',
            mime: 'image/jpeg',
            bytes: Uint8List(3),
            width: 30,
            height: 40,
          ),
        ],
      );
      final got = decodeAttachmentMessage(
        decrypt(prepared.ciphertext, key),
      )!.attachments.single;
      expect((got.width, got.height), (30, 40));
    });

    test('one that does not read is dropped, not the message', () {
      for (final (width, height) in <(Object?, Object?)>[
        (null, 40),
        (30, null),
        (0, 40),
        (30, -1),
        ('30', '40'),
        (30, 1 << 30),
        (1.5, 40),
      ]) {
        final json = jsonOf(encodeAttachmentMessage('hi', [file()]));
        ((json['attachments'] as List).single as Map)
          ..['width'] = width
          ..['height'] = height;
        final got = decodeAttachmentMessage(
          utf8.encode(jsonEncode(json)),
        )!.attachments.single;
        expect((got.width, got.height), (null, null));
        expect(got.name, 'beach.jpg');
      }
    });
  });

  test('a swapped chunk fails to open', () async {
    final key = channelKey();
    final plain = Uint8List(ChatCrypto.attachmentChunkBytes * 2);
    plain[0] = 1;
    plain[ChatCrypto.attachmentChunkBytes] = 2;
    final prepared = await prepareAttachmentMessage(
      crypto: crypto,
      channelId: channelId,
      keyVersion: keyVersion,
      channelKey: key,
      files: [
        AttachmentPlaintext(
          name: 'two.bin',
          mime: 'application/octet-stream',
          bytes: plain,
        ),
      ],
    );
    final described = decodeAttachmentMessage(
      decrypt(prepared.ciphertext, key),
    )!.attachments.single;
    final sealed = prepared.sealedBytes.single;
    final chunk = ChatCrypto.attachmentChunkBytes + 16;
    final swapped = Uint8List.fromList([
      ...sealed.sublist(chunk, chunk * 2),
      ...sealed.sublist(0, chunk),
    ]);
    final fileKey = crypto.sodium.secureCopy(described.key);
    addTearDown(fileKey.dispose);

    expect(
      crypto
          .openAttachment(
            key: fileKey,
            noncePrefix: described.nonce,
            input: Stream.fromIterable([swapped]),
            totalBytes: described.size,
          )
          .toList(),
      throwsA(isA<SodiumException>()),
    );
  });

  test('a thumbnail that would exceed the plaintext cap is dropped', () async {
    expect(
      chatAttachmentPlaintextMaxBytes,
      ChatMessagesService.maxCiphertextBytes -
          ChatConfig.ciphertextOverheadBytes,
    );

    final key = channelKey();
    // Base64 of this thumbnail is just under the cap, and the JSON around it
    // pushes the plaintext over, so it has to be dropped rather than refused.
    final tooBig = Uint8List(12255);
    tooBig[0] = 1;
    final small = Uint8List.fromList([4, 5, 6, 7]);
    final prepared = await prepareAttachmentMessage(
      crypto: crypto,
      channelId: channelId,
      keyVersion: keyVersion,
      channelKey: key,
      files: [
        AttachmentPlaintext(
          name: 'wide.bin',
          mime: 'application/octet-stream',
          bytes: Uint8List.fromList([1]),
          thumbnail: tooBig,
        ),
        AttachmentPlaintext(
          name: 'tiny.bin',
          mime: 'image/png',
          bytes: Uint8List.fromList([2, 3]),
          thumbnail: small,
        ),
      ],
    );

    final message = decrypt(prepared.ciphertext, key);
    expect(message.length, lessThanOrEqualTo(chatAttachmentPlaintextMaxBytes));
    expect(
      prepared.ciphertext.length,
      lessThanOrEqualTo(ChatMessagesService.maxCiphertextBytes),
    );
    expect(
      prepared.ciphertext.length,
      message.length + ChatConfig.ciphertextOverheadBytes,
    );
    final parsed = jsonDecode(utf8.decode(message)) as Map<String, dynamic>;
    expect(parsed.containsKey('text'), isFalse);
    expect(parsed['v'], 1);

    final decoded = decodeAttachmentMessage(message)!;
    expect(decoded.text, isEmpty);
    expect(decoded.attachments[0].thumbnail, isNull);
    expect(decoded.attachments[0].name, 'wide.bin');
    expect(decoded.attachments[1].thumbnail, small);
    expect(decoded.attachments[1].name, 'tiny.bin');

    final opened = await openAttachmentMessage(
      crypto: crypto,
      channelId: channelId,
      keyVersion: keyVersion,
      channelKey: key,
      ciphertext: prepared.ciphertext,
      sealedBytes: prepared.sealedBytes,
    );
    expect(opened.attachments[0].bytes, [1]);
    expect(opened.attachments[1].bytes, [2, 3]);
  });

  test('a message that still does not fit is refused', () async {
    final key = channelKey();
    expect(
      prepareAttachmentMessage(
        crypto: crypto,
        channelId: channelId,
        keyVersion: keyVersion,
        channelKey: key,
        text: 'a' * 20000,
        files: [
          AttachmentPlaintext(
            name: 'a.bin',
            mime: 'application/octet-stream',
            bytes: Uint8List.fromList([1]),
          ),
        ],
      ),
      throwsFormatException,
    );
  });

  test('postMessage JSON includes attachmentIds when they are passed', () {
    final id = 'ab' * 32;
    final ciphertext = Uint8List.fromList([1, 2, 3, 4]);
    final body = ChatMessagesService.postMessageBody(
      keyVersion: 2,
      ciphertext: ciphertext,
      clientMessageId: 'send-1',
      attachmentIds: [id],
      poll: const ChatPoll(allowChange: true),
    );

    expect(body['keyVersion'], 2);
    expect(body['ciphertext'], base64Encode(ciphertext));
    expect(body['clientMessageId'], 'send-1');
    expect(body['attachmentIds'], [id]);
    expect(body['poll'], {
      'allowChange': true,
      'anonymous': false,
      'resultsAfterClose': false,
    });
    expect(jsonEncode(body), contains('"attachmentIds"'));

    final plain = ChatMessagesService.postMessageBody(
      keyVersion: 2,
      ciphertext: ciphertext,
    );
    expect(plain.containsKey('attachmentIds'), isFalse);
    expect(plain.containsKey('clientMessageId'), isFalse);
    expect(plain.containsKey('poll'), isFalse);
    expect(jsonEncode(plain), isNot(contains('attachmentIds')));
  });

  // #4637: a link preview rides in the same JSON, and gives way to the text.
  group('link preview', () {
    const url = 'https://example.com/a';
    final picture = Uint8List.fromList(List.filled(6000, 7));
    final preview = ChatLinkPreview(url: url, title: 'Example', image: picture);

    test('round-trips, picture and all', () {
      final decoded = decodeAttachmentMessage(
        encodeAttachmentMessage('see $url', const [], preview: preview),
      )!;
      expect(decoded.text, 'see $url');
      expect(decoded.attachments, isEmpty);
      expect(decoded.preview?.url, url);
      expect(decoded.preview?.title, 'Example');
      expect(decoded.preview?.image, picture);
    });

    test('loses its picture first when the message would pass the cap', () {
      // Fits with the preview's text, not with its picture's 8000 base64.
      final text = 'see $url ${'a' * 10000}';
      final plain = encodeAttachmentMessage(text, const [], preview: preview);
      expect(plain.length, lessThanOrEqualTo(chatAttachmentPlaintextMaxBytes));
      final decoded = decodeAttachmentMessage(plain)!;
      expect(decoded.text, text);
      expect(decoded.preview?.title, 'Example');
      expect(decoded.preview?.image, isNull);
    });

    test('then gives way entirely, and the text still goes', () {
      final text = 'see $url ${'a' * (chatAttachmentPlaintextMaxBytes - 80)}';
      final plain = encodeAttachmentMessage(
        text,
        const [],
        preview: ChatLinkPreview(url: url, title: 'x' * 200),
      );
      expect(plain.length, lessThanOrEqualTo(chatAttachmentPlaintextMaxBytes));
      final decoded = decodeAttachmentMessage(plain)!;
      expect(decoded.text, text);
      expect(decoded.preview, isNull);
    });

    test('a preview that does not read costs the card, not the message', () {
      for (final bad in <Object?>[
        'not an object',
        {'url': 'javascript:alert(1)', 'title': 'x'},
        {'url': 42},
        {'title': 'no address'},
      ]) {
        final decoded = decodeAttachmentMessage(
          Uint8List.fromList(
            utf8.encode(
              jsonEncode({
                'v': 1,
                'text': 'hello',
                'attachments': <Object>[],
                'preview': bad,
              }),
            ),
          ),
        )!;
        expect(decoded.text, 'hello', reason: '$bad');
        expect(decoded.preview, isNull, reason: '$bad');
      }
    });
  });

  // #5944: "Ada is in voice" is text with a mark beside it.
  group('in voice', () {
    test('has the shape stickers use, with an empty room', () {
      final plain = encodeAttachmentMessage(
        'Ada is in voice',
        const [],
        inVoice: true,
      );
      expect(
        utf8.decode(plain),
        '{"v":1,"text":"Ada is in voice","attachments":[],"room":{}}',
      );

      // An older app's parser reads these two fields.
      final decoded = decodeAttachmentMessage(plain)!;
      expect(decoded.text, 'Ada is in voice');
      expect(decoded.attachments, isEmpty);
      expect(decoded.inVoice, isTrue);
    });

    test('no other message is one', () {
      for (final json in [
        '{"v":1,"text":"hi","attachments":[]}',
        '{"v":1,"text":"hi","attachments":[],"room":true}',
      ]) {
        final decoded = decodeAttachmentMessage(utf8.encode(json))!;
        expect(decoded.inVoice, isFalse, reason: json);
        expect(decoded.text, 'hi', reason: json);
      }
    });
  });

  // #4410: a sticker is a reference in the same JSON, never an image.
  group('sticker', () {
    const cat = ChatStickerItem(
      pack: 'quark',
      id: 'waving-cat',
      name: 'waving cat',
    );
    Uint8List json(Map<String, Object?> map) =>
        Uint8List.fromList(utf8.encode(jsonEncode(map)));

    test('travels as pack, id and name beside a fallback caption', () {
      final plain = encodeAttachmentMessage(
        '[Sticker: waving cat]',
        const [],
        sticker: cat,
      );
      expect(jsonDecode(utf8.decode(plain)), {
        'v': 1,
        'text': '[Sticker: waving cat]',
        'attachments': <Object>[],
        'sticker': {'pack': 'quark', 'id': 'waving-cat', 'name': 'waving cat'},
      });
      // A reference costs a few bytes, not a picture.
      expect(plain.length, lessThan(160));

      final decoded = decodeAttachmentMessage(plain)!;
      expect(decoded.sticker, cat);
      expect(decoded.text, '[Sticker: waving cat]');
      expect(decoded.attachments, isEmpty);
    });

    test('keeps a sticker id this app does not have, for its placeholder', () {
      final decoded = decodeAttachmentMessage(
        json({
          'v': 1,
          'text': '[Sticker: dancing llama]',
          'attachments': <Object>[],
          'sticker': {
            'pack': 'quark',
            'id': 'dancing-llama',
            'name': 'dancing llama',
          },
        }),
      )!;
      expect(decoded.sticker?.id, 'dancing-llama');
      expect(decoded.sticker?.name, 'dancing llama');
      expect(ChatStickers.find('quark', 'dancing-llama'), isNull);
    });

    test('carries a reply with it', () {
      final decoded = decodeAttachmentMessage(
        encodeAttachmentMessage(
          '[Sticker: waving cat]',
          const [],
          replyTo: 41,
          sticker: cat,
        ),
      )!;
      expect(decoded.replyTo, 41);
      expect(decoded.sticker, cat);
    });

    test('an app that predates stickers reads only the caption', () {
      // What such an app reads: `text` and `attachments`, nothing else.
      final map =
          jsonDecode(
                utf8.decode(
                  encodeAttachmentMessage(
                    '[Sticker: waving cat]',
                    const [],
                    sticker: cat,
                  ),
                ),
              )
              as Map<String, dynamic>;
      expect(map['text'], '[Sticker: waving cat]');
      expect(map['attachments'], isEmpty);
    });

    test('a sticker that does not read costs the sticker, not the message', () {
      for (final bad in <Object?>[
        'waving-cat',
        {'pack': 'quark', 'id': 'waving-cat'},
        {'pack': 'quark', 'id': 'Waving Cat', 'name': 'x'},
        {'pack': '../etc', 'id': 'waving-cat', 'name': 'x'},
        {'pack': 'quark', 'id': 'waving-cat', 'name': '  '},
        {'pack': 'quark', 'id': 'waving-cat', 'name': 'x' * 101},
        {'pack': 'quark', 'id': 7, 'name': 'x'},
      ]) {
        final decoded = decodeAttachmentMessage(
          json({
            'v': 1,
            'text': '[Sticker: waving cat]',
            'attachments': <Object>[],
            'sticker': bad,
          }),
        )!;
        expect(decoded.sticker, isNull, reason: '$bad');
        expect(decoded.text, '[Sticker: waving cat]', reason: '$bad');
      }
    });
  });

  group('a voice message (#5837)', () {
    const voice = ChatVoiceItem(
      duration: Duration(milliseconds: 4200),
      levels: [0.1, 1, 0],
    );

    test('carries its length and waveform beside an ordinary file', () async {
      final key = channelKey();
      final prepared = await prepareAttachmentMessage(
        crypto: crypto,
        channelId: channelId,
        keyVersion: keyVersion,
        channelKey: key,
        text: '',
        files: [
          AttachmentPlaintext(
            name: 'Voice message.m4a',
            mime: 'audio/mp4',
            bytes: Uint8List.fromList([1, 2]),
            voice: voice,
          ),
        ],
      );
      final plain = decrypt(prepared.ciphertext, key);
      final file =
          ((jsonDecode(utf8.decode(plain)) as Map)['attachments'] as List)
                  .single
              as Map;

      expect(file['voice'], {
        'durationMs': 4200,
        'levels': [10, 100, 0],
      });
      // What an app from before voice messages needs to show a file.
      expect(file['name'], 'Voice message.m4a');
      expect(file['mime'], 'audio/mp4');
      final read = decodeAttachmentMessage(plain)!.attachments.single;
      expect(read.voice, voice);
      expect(read.label, 'Voice message');
    });

    test('one that does not read opens as a file', () {
      AttachmentDescriptor read(Object? voice, {String mime = 'audio/mp4'}) =>
          decodeAttachmentMessage(
            utf8.encode(
              jsonEncode({
                'v': 1,
                'text': '',
                'attachments': [
                  {
                    'id': 'a' * 64,
                    'key': base64Encode(Uint8List(32)),
                    'nonce': base64Encode(Uint8List(16)),
                    'name': 'a.m4a',
                    'mime': mime,
                    'size': 2,
                    'voice': ?voice,
                  },
                ],
              }),
            ),
          )!.attachments.single;

      expect(read({'durationMs': 1}).voice, isNotNull);
      expect(read({'durationMs': 1}, mime: 'image/png').voice, isNull);
      for (final bad in <Object?>[
        null,
        'yes',
        <String, Object>{},
        {'durationMs': 0},
        {'durationMs': 1.5},
        {'durationMs': 1 << 40},
        {'durationMs': 1, 'levels': 3},
        {
          'durationMs': 1,
          'levels': [101],
        },
        {
          'durationMs': 1,
          'levels': ['a'],
        },
        {'durationMs': 1, 'levels': List.filled(65, 1)},
      ]) {
        final file = read(bad);
        expect(file.voice, isNull, reason: '$bad');
        expect(file.label, 'a.m4a');
      }
    });
  });
}
