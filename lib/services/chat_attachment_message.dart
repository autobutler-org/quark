import 'dart:convert';
import 'dart:typed_data';

import 'package:quark/models/chat_link_preview.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/chat_messages_service.dart';
import 'package:quark/utils/chat_config.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:sodium/sodium_sumo.dart';

/// The most bytes an attachment message's JSON may be before encryption.
///
/// [ChatCrypto.encrypt] adds a 24-byte nonce and a 16-byte tag, and the
/// Quark refuses a ciphertext past [ChatMessagesService.maxCiphertextBytes]
/// (16384). 16384 - 40 = 16344. A longer JSON is refused. The cap is not
/// raised.
const int chatAttachmentPlaintextMaxBytes =
    ChatMessagesService.maxCiphertextBytes - ChatConfig.ciphertextOverheadBytes;

/// Poly1305 tag appended to each sealed chunk. [ChatCrypto] keeps the
/// libsodium size private; the attachment format fixes it at 16 bytes.
const int _chunkTagBytes = 16;

final RegExp _attachmentIdPattern = RegExp(r'^[0-9a-f]{64}$');

/// A sticker's pack or id (#4410): lowercase words joined by `-`.
final RegExp _stickerIdPattern = RegExp(r'^[a-z0-9]+(-[a-z0-9]+)*$');

/// The longest sticker pack, id or name a message may carry, in UTF-16 code
/// units. A sticker reference is a few bytes; anything longer is not one.
const int _stickerFieldMaxLength = 100;

/// One file to seal into a chat message (#2425).
///
/// [bytes] is the plaintext the caller already holds. Sealing reads it as
/// slices and does not copy it into a second buffer.
class AttachmentPlaintext {
  /// [name] and [mime] travel inside the message. [thumbnail], when set, is
  /// raw image bytes, not a second ciphertext: the message encryption covers
  /// it. It is dropped, longest first, when the JSON would pass
  /// [chatAttachmentPlaintextMaxBytes].
  const AttachmentPlaintext({
    required this.name,
    required this.mime,
    required this.bytes,
    this.thumbnail,
    this.width,
    this.height,
    this.voice,
  });

  /// File name as the sender wants it shown.
  final String name;

  /// Media type, for example `image/jpeg`.
  final String mime;

  /// Plaintext bytes.
  final Uint8List bytes;

  /// Optional thumbnail. Omitted from the JSON when null or empty.
  final Uint8List? thumbnail;

  /// The picture's width as displayed (#5836). Omitted when null.
  final int? width;

  /// The picture's height as displayed. Omitted when null.
  final int? height;

  /// What makes this a voice message (#5837). Omitted when null.
  final ChatVoiceItem? voice;
}

/// What [prepareAttachmentMessage] returns, ready to upload and post.
class PreparedAttachmentMessage {
  /// [attachmentIds] and [sealedBytes] are in the same order.
  const PreparedAttachmentMessage({
    required this.ciphertext,
    required this.attachmentIds,
    required this.sealedBytes,
  });

  /// `nonce || ciphertext` of the JSON plaintext, under the channel key.
  final Uint8List ciphertext;

  /// Ids to send as `attachmentIds` on the post. Each is 64 lowercase hex
  /// characters.
  final List<String> attachmentIds;

  /// Sealed chunks of each file, concatenated, one buffer per id.
  final List<Uint8List> sealedBytes;
}

/// One file as a decrypted attachment message describes it.
class AttachmentDescriptor {
  /// [key] is 32 bytes and [nonce] is 16. [thumbnail] is null when the
  /// sender omitted it or it was dropped to fit the cap.
  const AttachmentDescriptor({
    required this.id,
    required this.key,
    required this.nonce,
    required this.name,
    required this.mime,
    required this.size,
    this.thumbnail,
    this.width,
    this.height,
    this.voice,
  });

  /// 64 lowercase hex characters, chosen by the sender.
  final String id;

  /// File key. 32 bytes.
  final Uint8List key;

  /// Nonce prefix. 16 bytes. The chunk index is not stored.
  final Uint8List nonce;

  /// File name from the sender.
  final String name;

  /// Media type from the sender.
  final String mime;

  /// Plaintext size in bytes.
  final int size;

  /// Raw thumbnail bytes, or null.
  final Uint8List? thumbnail;

  /// The width in pixels of a photo or a video as displayed, after any
  /// rotation in its metadata (#5836), or null when the sender gave none.
  final int? width;

  /// The height that goes with [width]; both are set or neither is.
  final int? height;

  /// What makes this a voice message (#5837), or null for any other file.
  final ChatVoiceItem? voice;

  /// What a list calls it: its [name], or "Voice message".
  String get label => voice == null ? name : ChatVoiceItem.label;
}

/// An attachment message after decryption, before its files are opened.
class DecodedAttachmentMessage {
  /// [text] is the caption, empty when the sender omitted it.
  const DecodedAttachmentMessage({
    required this.text,
    required this.attachments,
    this.replyTo,
    this.preview,
    this.forwarded = false,
    this.sticker,
    this.inVoice = false,
    this.scheduledFor,
  });

  /// Caption. Empty when the JSON had no `text` field.
  final String text;

  /// Files in the order the JSON listed them.
  final List<AttachmentDescriptor> attachments;

  /// The id of the message this one quotes (#2426), or null.
  final int? replyTo;

  /// The preview of the first web address in [text] (#4637), or null when
  /// the sender made none or it would not read.
  final ChatLinkPreview? preview;

  /// Whether the sender forwarded this as a copy of another message
  /// (#4638). Nothing says who wrote that one or where.
  final bool forwarded;

  /// The bundled sticker the message is (#4410), by pack, id and name, or
  /// null. [text] then holds the caption an older app shows in its place.
  final ChatStickerItem? sticker;

  /// Whether the message says its author is in the direct message's voice room
  /// (#5944). [text] then says so for an older app.
  final bool inVoice;

  /// When this message was originally scheduled to deliver on the sender's
  /// device, carried only when it was sent late because the device was offline
  /// or asleep at the scheduled time (#5499).
  final DateTime? scheduledFor;
}

/// One opened file: the descriptor from the message and its plaintext.
class OpenedAttachment {
  /// [bytes] is the plaintext [ChatCrypto.sealAttachment] was given.
  const OpenedAttachment({required this.descriptor, required this.bytes});

  /// Name, media type, size, and key the message carried.
  final AttachmentDescriptor descriptor;

  /// Plaintext.
  final Uint8List bytes;
}

/// A decrypted message. [attachments] is empty when it was ordinary text.
class OpenedAttachmentMessage {
  /// [text] is the whole message when [attachments] is empty and the
  /// plaintext was not attachment JSON, and the caption when it was.
  const OpenedAttachmentMessage({
    required this.text,
    required this.attachments,
  });

  /// Caption, or the text of a message that was not attachment JSON.
  final String text;

  /// Opened files. Empty for a text message.
  final List<OpenedAttachment> attachments;
}

/// A file sealed and described, before the JSON is built.
class _SealedFile {
  _SealedFile({
    required this.id,
    required this.key,
    required this.nonce,
    required this.name,
    required this.mime,
    required this.size,
    required this.thumbnail,
    required this.width,
    required this.height,
    required this.voice,
    required this.sealed,
  });

  final String id;
  final Uint8List key;
  final Uint8List nonce;
  final String name;
  final String mime;
  final int size;
  final Uint8List? thumbnail;
  final int? width;
  final int? height;
  final ChatVoiceItem? voice;
  final Uint8List sealed;
}

/// Seals [files] and encrypts the message that carries their keys (#2425).
///
/// Each file gets a random id, a file key, and a nonce prefix. The plaintext
/// is sealed with [ChatCrypto.sealAttachment]. The JSON is encrypted with
/// [ChatCrypto.encrypt] under [channelKey], bound to [channelId] and
/// [keyVersion] with [ChatCrypto.messageAad], the same as a text message.
///
/// [text] is omitted from the JSON when it is empty. Thumbnails are omitted
/// when absent, and dropped longest first while the JSON is over
/// [chatAttachmentPlaintextMaxBytes]. When it still does not fit, this throws
/// a [FormatException]. A message with no files is not this JSON: that throws
/// [ArgumentError], and the caller encrypts the text on its own.
///
/// File keys created here are disposed before this returns. [channelKey]
/// belongs to the caller.
Future<PreparedAttachmentMessage> prepareAttachmentMessage({
  required ChatCrypto crypto,
  required int channelId,
  required int keyVersion,
  required SecureKey channelKey,
  String text = '',
  required List<AttachmentPlaintext> files,
}) async {
  if (files.isEmpty) {
    throw ArgumentError.value(
      files,
      'files',
      'a message with no files is encrypted as text',
    );
  }
  final keys = <SecureKey>[];
  final sealed = <_SealedFile>[];
  try {
    for (final file in files) {
      final key = crypto.newAttachmentKey();
      keys.add(key);
      final nonce = crypto.newAttachmentNoncePrefix();
      final bytes = await _seal(crypto, key, nonce, file.bytes);
      sealed.add(
        _SealedFile(
          id: newChatAttachmentId(crypto),
          key: key.extractBytes(),
          nonce: nonce,
          name: file.name,
          mime: file.mime,
          size: file.bytes.length,
          thumbnail: file.thumbnail,
          width: file.width,
          height: file.height,
          voice: file.voice,
          sealed: bytes,
        ),
      );
    }
    final plain = _encodeToFit(text, sealed);
    final Uint8List ciphertext;
    try {
      ciphertext = crypto.encrypt(
        plain,
        channelKey,
        additionalData: crypto.messageAad(
          channelId: channelId,
          keyVersion: keyVersion,
        ),
      );
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
    if (ciphertext.length > ChatMessagesService.maxCiphertextBytes) {
      throw FormatException(
        'This message is too large to send. It has to fit in '
        '$chatAttachmentPlaintextMaxBytes bytes.',
      );
    }
    return PreparedAttachmentMessage(
      ciphertext: ciphertext,
      attachmentIds: [for (final file in sealed) file.id],
      sealedBytes: [for (final file in sealed) file.sealed],
    );
  } finally {
    for (final file in sealed) {
      file.key.fillRange(0, file.key.length, 0);
      file.nonce.fillRange(0, file.nonce.length, 0);
    }
    for (final key in keys) {
      key.dispose();
    }
  }
}

/// Decrypts [ciphertext] and opens each file in [sealedBytes].
///
/// [sealedBytes] is in the same order as the message's attachments, one
/// buffer of sealed chunks per file. A plaintext that is not attachment JSON
/// comes back as [OpenedAttachmentMessage.text] with no files, which is how a
/// normal text message stays text.
///
/// The file keys are copied out of the message and disposed after each file
/// is opened. [channelKey] belongs to the caller.
Future<OpenedAttachmentMessage> openAttachmentMessage({
  required ChatCrypto crypto,
  required int channelId,
  required int keyVersion,
  required SecureKey channelKey,
  required Uint8List ciphertext,
  List<Uint8List> sealedBytes = const [],
}) async {
  final plain = crypto.decrypt(
    ciphertext,
    channelKey,
    additionalData: crypto.messageAad(
      channelId: channelId,
      keyVersion: keyVersion,
    ),
  );
  final decoded = decodeAttachmentMessage(plain);
  if (decoded == null) {
    return OpenedAttachmentMessage(
      text: utf8.decode(plain),
      attachments: const [],
    );
  }
  if (sealedBytes.length != decoded.attachments.length) {
    throw const FormatException('The sealed files do not match this message.');
  }
  final opened = <OpenedAttachment>[];
  for (var i = 0; i < decoded.attachments.length; i++) {
    final described = decoded.attachments[i];
    final key = crypto.sodium.secureCopy(described.key);
    try {
      opened.add(
        OpenedAttachment(
          descriptor: described,
          bytes: await _open(crypto, key, described, sealedBytes[i]),
        ),
      );
    } finally {
      key.dispose();
    }
  }
  return OpenedAttachmentMessage(text: decoded.text, attachments: opened);
}

/// Reads [plaintext] as an attachment message.
///
/// An object with `"v": 1` and `"attachments"` is that message. Anything
/// else, including other JSON, is a text message and this returns null. A
/// message that claims the shape but is malformed throws [FormatException].
/// A quote-reply (#2426) is this shape too, with `"replyTo"` naming the
/// message it quotes and, when it carries no file, an empty list. A link
/// preview (#4637) is this shape too, under `"preview"`; one that does not
/// read is dropped, and the message still opens. A client that knows nothing
/// of previews ignores the field and shows the text. A forwarded copy
/// (#4638) carries `"forwarded": true`, which an older client ignores the
/// same way. A sticker (#4410) carries `"sticker"` with its `pack`, `id` and
/// `name`, no files, and `[Sticker: <name>]` as its text, which is what an
/// older client shows; one that does not read is dropped, like a preview,
/// and the message opens as that text. A voice message (#5837) is an
/// attachment with a `"voice"` object holding its `durationMs` and up to 64
/// `levels`, which an older client ignores, showing a file. The message that
/// says someone is in voice (#5944) carries an empty `"room"` object and no
/// files, and an older client shows its text.
DecodedAttachmentMessage? decodeAttachmentMessage(Uint8List plaintext) {
  final text = utf8.decode(plaintext);
  final Object? parsed;
  try {
    parsed = jsonDecode(text);
  } on FormatException {
    return null;
  }
  if (parsed is! Map<String, dynamic>) return null;
  if (parsed['v'] != 1 || !parsed.containsKey('attachments')) return null;
  return _readMessage(parsed);
}

DecodedAttachmentMessage _readMessage(Map<String, dynamic> json) {
  final text = json['text'];
  if (text != null && text is! String) {
    throw const FormatException('An attachment message caption must be text.');
  }
  final raw = json['attachments'];
  if (raw is! List) {
    throw const FormatException('An attachment message needs a list of files.');
  }
  final replyTo = json['replyTo'];
  if (replyTo != null && replyTo is! int) {
    throw const FormatException('A quoted message id must be a number.');
  }
  final forwarded = json['forwarded'];
  if (forwarded != null && forwarded is! bool) {
    throw const FormatException('A forwarded mark must be true or false.');
  }
  final scheduledRaw = json['scheduledFor'];
  final scheduledFor = scheduledRaw is String
      ? DateTime.tryParse(scheduledRaw)?.toUtc()
      : null;
  return DecodedAttachmentMessage(
    text: text ?? '',
    attachments: [for (final item in raw) _readAttachment(item)],
    replyTo: replyTo as int?,
    preview: ChatLinkPreview.fromJson(json['preview']),
    forwarded: forwarded == true,
    sticker: _readSticker(json['sticker']),
    inVoice: json['room'] is Map,
    scheduledFor: scheduledFor,
  );
}

/// The sticker [json] names, or null when it is missing or does not read.
ChatStickerItem? _readSticker(Object? json) {
  if (json is! Map<String, dynamic>) return null;
  final pack = json['pack'];
  final id = json['id'];
  final name = json['name'];
  if (pack is! String ||
      id is! String ||
      name is! String ||
      pack.length > _stickerFieldMaxLength ||
      id.length > _stickerFieldMaxLength ||
      name.length > _stickerFieldMaxLength ||
      name.trim().isEmpty ||
      !_stickerIdPattern.hasMatch(pack) ||
      !_stickerIdPattern.hasMatch(id)) {
    return null;
  }
  return ChatStickerItem(pack: pack, id: id, name: name.trim());
}

AttachmentDescriptor _readAttachment(Object? item) {
  if (item is! Map<String, dynamic>) {
    throw const FormatException('An attachment must be an object.');
  }
  final id = item['id'];
  if (id is! String || !_attachmentIdPattern.hasMatch(id)) {
    throw const FormatException(
      'An attachment id is 64 lowercase hex characters.',
    );
  }
  final name = item['name'];
  final mime = item['mime'];
  final size = item['size'];
  if (name is! String || mime is! String) {
    throw const FormatException('An attachment needs a name and a media type.');
  }
  if (size is! int || size < 0) {
    throw const FormatException('An attachment size is not valid.');
  }
  Uint8List? thumbnail;
  if (item.containsKey('thumbnail') && item['thumbnail'] != null) {
    thumbnail = _decodeBase64(
      item['thumbnail'],
      null,
      'An attachment thumbnail',
    );
  }
  final dimensions = _readDimensions(item['width'], item['height']);
  return AttachmentDescriptor(
    id: id,
    key: _decodeBase64(item['key'], 32, 'An attachment key'),
    nonce: _decodeBase64(item['nonce'], 16, 'An attachment nonce'),
    name: name,
    mime: mime,
    size: size,
    thumbnail: thumbnail,
    width: dimensions?.width,
    height: dimensions?.height,
    voice: _readVoice(item['voice'], mime),
  );
}

/// The largest side a picture may claim. Anything past it is no photo.
const int _maxPictureSide = 1 << 20;

/// [width] and [height] as a picture's size, or null when either is missing
/// or does not read. They only shape the row, so a bad one never costs the
/// message.
({int width, int height})? _readDimensions(Object? width, Object? height) {
  bool reads(int side) => side > 0 && side <= _maxPictureSide;
  if (width is! int || height is! int || !reads(width) || !reads(height)) {
    return null;
  }
  return (width: width, height: height);
}

/// The longest a voice message may claim to be. Anything past it is not one.
const int _maxVoiceMilliseconds = 24 * 60 * 60 * 1000;

/// What the `voice` of an attachment of type [mime] says (#5837), or null
/// when it is missing or does not read. The message then still opens, with
/// the recording as an ordinary file.
ChatVoiceItem? _readVoice(Object? json, String mime) {
  if (json is! Map<String, dynamic> ||
      !mime.trim().toLowerCase().startsWith('audio/')) {
    return null;
  }
  final milliseconds = json['durationMs'];
  final levels = json['levels'] ?? const <Object?>[];
  if (milliseconds is! int ||
      milliseconds <= 0 ||
      milliseconds > _maxVoiceMilliseconds ||
      levels is! List ||
      levels.length > ChatVoiceItem.maxLevels ||
      levels.any((level) => level is! int || level < 0 || level > 100)) {
    return null;
  }
  return ChatVoiceItem(
    duration: Duration(milliseconds: milliseconds),
    levels: [for (final level in levels.cast<int>()) level / 100],
  );
}

/// [voice] as [_readVoice] reads it, each level a percentage.
Map<String, Object> _voiceMap(ChatVoiceItem voice) => {
  'durationMs': voice.duration.inMilliseconds,
  if (voice.levels.isNotEmpty)
    'levels': [for (final level in voice.levels) (level * 100).round()],
};

Uint8List _decodeBase64(Object? value, int? length, String what) {
  if (value is! String) throw FormatException('$what is not valid.');
  final Uint8List bytes;
  try {
    bytes = base64Decode(value);
  } on FormatException {
    throw FormatException('$what is not valid.');
  }
  if (length != null && bytes.length != length) {
    throw FormatException('$what is not valid.');
  }
  return bytes;
}

/// A new attachment id: 32 random bytes as 64 lowercase hex characters,
/// which the client chooses and the Quark files the ciphertext under.
String newChatAttachmentId(ChatCrypto crypto) {
  final bytes = crypto.sodium.randombytes.buf(32);
  final hex = StringBuffer();
  for (final byte in bytes) {
    hex.write(byte.toRadixString(16).padLeft(2, '0'));
  }
  return hex.toString();
}

/// Views of [bytes], not copies. An empty file yields nothing.
Stream<List<int>> _byteSlices(Uint8List bytes) {
  if (bytes.isEmpty) return const Stream<List<int>>.empty();
  final size = ChatCrypto.attachmentChunkBytes;
  final slices = <Uint8List>[];
  for (var offset = 0; offset < bytes.length; offset += size) {
    final end = offset + size < bytes.length ? offset + size : bytes.length;
    slices.add(Uint8List.sublistView(bytes, offset, end));
  }
  return Stream.fromIterable(slices);
}

int _sealedLength(int totalBytes) {
  if (totalBytes == 0) return 0;
  final chunks =
      (totalBytes + ChatCrypto.attachmentChunkBytes - 1) ~/
      ChatCrypto.attachmentChunkBytes;
  return totalBytes + chunks * _chunkTagBytes;
}

Future<Uint8List> _seal(
  ChatCrypto crypto,
  SecureKey key,
  Uint8List nonce,
  Uint8List bytes,
) async {
  final out = Uint8List(_sealedLength(bytes.length));
  var offset = 0;
  await for (final part in crypto.sealAttachment(
    key: key,
    noncePrefix: nonce,
    input: _byteSlices(bytes),
    totalBytes: bytes.length,
  )) {
    final end = offset + part.length;
    if (end > out.length) {
      throw const FormatException('sealed attachment is longer than it claims');
    }
    out.setRange(offset, end, part);
    offset = end;
  }
  if (offset != out.length) {
    throw const FormatException('sealed attachment has the wrong length');
  }
  return out;
}

Future<Uint8List> _open(
  ChatCrypto crypto,
  SecureKey key,
  AttachmentDescriptor described,
  Uint8List sealed,
) async {
  final out = Uint8List(described.size);
  var offset = 0;
  await for (final part in crypto.openAttachment(
    key: key,
    noncePrefix: described.nonce,
    input: _byteSlices(sealed),
    totalBytes: described.size,
  )) {
    final end = offset + part.length;
    if (end > out.length) {
      throw const FormatException('attachment is longer than it claims');
    }
    out.setRange(offset, end, part);
    offset = end;
  }
  if (offset != out.length) {
    throw const FormatException('attachment truncated');
  }
  return out;
}

Uint8List _encodeToFit(String text, List<_SealedFile> files) {
  final dropped = <int>{};
  // A thumbnail whose base64 alone exceeds the cap can never be kept.
  // Drop those before encoding so a large image is not copied into the JSON.
  for (var i = 0; i < files.length; i++) {
    final thumb = files[i].thumbnail;
    if (thumb == null || thumb.isEmpty) continue;
    if (_base64Length(thumb.length) >= chatAttachmentPlaintextMaxBytes) {
      dropped.add(i);
    }
  }
  while (true) {
    final encoded = _encode(text, files, dropped);
    if (encoded.length <= chatAttachmentPlaintextMaxBytes) return encoded;
    final index = _longestThumbnail(files, dropped);
    if (index < 0) {
      encoded.fillRange(0, encoded.length, 0);
      throw FormatException(
        'This message is too large to send. It has to fit in '
        '$chatAttachmentPlaintextMaxBytes bytes.',
      );
    }
    encoded.fillRange(0, encoded.length, 0);
    dropped.add(index);
  }
}

int _base64Length(int n) => n == 0 ? 0 : 4 * ((n + 2) ~/ 3);

int _longestThumbnail(List<_SealedFile> files, Set<int> dropped) {
  var index = -1;
  var length = 0;
  for (var i = 0; i < files.length; i++) {
    if (dropped.contains(i)) continue;
    final thumb = files[i].thumbnail;
    if (thumb == null || thumb.isEmpty) continue;
    if (thumb.length > length) {
      length = thumb.length;
      index = i;
    }
  }
  return index;
}

Uint8List _encode(String text, List<_SealedFile> files, Set<int> dropped) =>
    utf8.encode(jsonEncode(_messageMap(text, files, dropped)));

Map<String, Object> _messageMap(
  String text,
  List<_SealedFile> files,
  Set<int> dropped,
) => _describedMap(text, [
  for (var i = 0; i < files.length; i++)
    AttachmentDescriptor(
      id: files[i].id,
      key: files[i].key,
      nonce: files[i].nonce,
      name: files[i].name,
      mime: files[i].mime,
      size: files[i].size,
      thumbnail: dropped.contains(i) ? null : files[i].thumbnail,
      width: files[i].width,
      height: files[i].height,
      voice: files[i].voice,
    ),
]);

/// The plaintext of an attachment message whose files are already sealed
/// and uploaded, with [text] as its caption: what an edit sends, so the
/// files and their keys stay with the message (#2426). [replyTo] names the
/// message it quotes; a reply with no file is this shape with no files, and
/// so is a text message with a link [preview] (#4637). [forwarded] marks a
/// copy forwarded from another message (#4638). [sticker] names the bundled
/// sticker the message is (#4410), with [text] its fallback caption. [inVoice]
/// marks the message that says its author is in voice (#5944).
///
/// The preview gives way first when the JSON would pass
/// [chatAttachmentPlaintextMaxBytes]: its picture, then the rest of it. The
/// caller checks the size of what is left, since an edit can't drop a file
/// thumbnail the readers already have.
Uint8List encodeAttachmentMessage(
  String text,
  List<AttachmentDescriptor> files, {
  int? replyTo,
  ChatLinkPreview? preview,
  bool forwarded = false,
  ChatStickerItem? sticker,
  bool inVoice = false,
  DateTime? scheduledFor,
}) {
  final image = preview?.image;
  final tries = [
    preview,
    if (image != null && image.isNotEmpty) preview!.withoutImage(),
    if (preview != null) null,
  ];
  late Uint8List encoded;
  for (final (index, attempt) in tries.indexed) {
    encoded = utf8.encode(
      jsonEncode(
        _describedMap(
          text,
          files,
          replyTo: replyTo,
          preview: attempt,
          forwarded: forwarded,
          sticker: sticker,
          inVoice: inVoice,
          scheduledFor: scheduledFor,
        ),
      ),
    );
    if (encoded.length <= chatAttachmentPlaintextMaxBytes ||
        index == tries.length - 1) {
      break;
    }
    encoded.fillRange(0, encoded.length, 0);
  }
  return encoded;
}

Map<String, Object> _describedMap(
  String text,
  List<AttachmentDescriptor> files, {
  int? replyTo,
  ChatLinkPreview? preview,
  bool forwarded = false,
  ChatStickerItem? sticker,
  bool inVoice = false,
  DateTime? scheduledFor,
}) => {
  'v': 1,
  if (text.isNotEmpty) 'text': text,
  'attachments': [for (final file in files) _attachmentMap(file)],
  'replyTo': ?replyTo,
  'preview': ?preview?.toJson(),
  if (forwarded) 'forwarded': true,
  if (sticker != null)
    'sticker': {'pack': sticker.pack, 'id': sticker.id, 'name': sticker.name},
  if (inVoice) 'room': const <String, Object>{},
  if (scheduledFor != null)
    'scheduledFor': scheduledFor.toUtc().toIso8601String(),
};

Map<String, Object> _attachmentMap(AttachmentDescriptor file) {
  final thumb = file.thumbnail;
  return {
    'id': file.id,
    'key': base64Encode(file.key),
    'nonce': base64Encode(file.nonce),
    'name': file.name,
    'mime': file.mime,
    'size': file.size,
    if (thumb != null && thumb.isNotEmpty) 'thumbnail': base64Encode(thumb),
    'width': ?file.width,
    'height': ?file.height,
    if (file.voice case final voice?) 'voice': _voiceMap(voice),
  };
}
