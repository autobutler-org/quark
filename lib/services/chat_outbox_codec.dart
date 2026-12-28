import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:quark/models/chat_link_preview.dart';
import 'package:quark/models/chat_outbox_entry.dart';
import 'package:quark/services/chat_attachment_message.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:sodium/sodium_sumo.dart';

/// Opened display summary of an outbox entry's ciphertext, held in memory only
/// and never written back to disk (#3702).
class ChatOutboxPreview {
  /// Creates a decoded preview.
  const ChatOutboxPreview({
    required this.text,
    this.isSticker = false,
    this.replyTo,
    this.attachmentNames = const [],
  });

  /// Display text (or caption for an attachment message) for the outbox row.
  final String text;

  /// Whether the entry is a bundled sticker (omitted from Copy to draft and
  /// Edit while waiting).
  final bool isSticker;

  /// Quoted message id if this entry is a quote-reply, or null.
  final int? replyTo;

  /// What to call each attachment in the encrypted payload, in order: its file
  /// name, or "Voice message".
  final List<String> attachmentNames;
}

/// Cryptographic envelope and message payload helpers for the durable chat
/// outbox (#3702).
///
/// Builds strictly on existing [ChatCrypto] primitives without altering chat
/// message encryption or account key handling:
/// - **Store envelope key:** keyed BLAKE2b-256 of `"quark-chat-store-key-v1\0" ||
///   identity.seeds` under a 32-byte random device key kept in the platform
///   keystore (`first_unlock_this_device`).
/// - **File AAD:** `"quark-chat-store-v1\0" || sha256(host) || be64(userId) ||
///   "outbox\0" || be64(0)` so a file copied across hosts, accounts, or file
///   kinds fails authentication and is deleted.
/// - **Message payload:** matches `ChatMessagesController._plaintext` (plain
///   UTF-8 text or v1 JSON envelope for attachments, quote-replies, previews,
///   and stickers) sealed under the channel key with `ChatCrypto.messageAad`.
abstract final class ChatOutboxCodec {
  /// Byte length of the random per-device key stored in the platform keystore.
  static const int deviceKeyBytes = 32;

  /// Poly1305 tag length appended to each sealed attachment chunk, matching
  /// `chat_attachment_message.dart`.
  static const int _attachmentChunkTagBytes = 16;

  static const String _storeKeyDomain = 'quark-chat-store-key-v1';
  static const String _storeAadDomain = 'quark-chat-store-v1';
  static const String _outboxKind = 'outbox';

  /// Sealed ciphertext byte length of an attachment whose plaintext is
  /// [plaintextBytes] bytes long under `ChatCrypto.sealAttachment`.
  static int sealedAttachmentLength(int plaintextBytes) {
    if (plaintextBytes <= 0) return 0;
    final chunks =
        (plaintextBytes + ChatCrypto.attachmentChunkBytes - 1) ~/
        ChatCrypto.attachmentChunkBytes;
    return plaintextBytes + chunks * _attachmentChunkTagBytes;
  }

  /// Derives the 32-byte XChaCha20-Poly1305 envelope key from both
  /// [identity]'s unlocked seeds and [deviceKey]. The caller disposes the
  /// returned [SecureKey].
  static SecureKey deriveEnvelopeKey(
    ChatCrypto crypto,
    ChatIdentity identity,
    Uint8List deviceKey,
  ) {
    final secret = crypto.sodium.secureCopy(deviceKey);
    final message = Uint8List.fromList([
      ...utf8.encode(_storeKeyDomain),
      0,
      ...identity.seeds,
    ]);
    final derived = crypto.sodium.crypto.genericHash(
      message: message,
      key: secret,
      outLen: deviceKeyBytes,
    );
    try {
      return crypto.sodium.secureCopy(derived);
    } finally {
      secret.dispose();
      message.fillRange(0, message.length, 0);
      derived.fillRange(0, derived.length, 0);
    }
  }

  /// Additional authenticated data binding the sealed `outbox.bin` envelope to
  /// [host], [userId], and the `outbox` file kind.
  static Uint8List envelopeAad({required String host, required int userId}) =>
      storeAad(host: host, userId: userId, kind: _outboxKind);

  /// Additional authenticated data binding one sealed file of the on-device
  /// chat store to [host], [userId], its [kind] and the channel [id] it is
  /// for, 0 for a file that is the account's. A file moved to another
  /// account, renamed to another channel or swapped for another kind fails
  /// authentication.
  static Uint8List storeAad({
    required String host,
    required int userId,
    required String kind,
    int id = 0,
  }) => Uint8List.fromList([
    ...utf8.encode(_storeAadDomain),
    0,
    ...sha256.convert(utf8.encode(host)).bytes,
    ..._be64(userId),
    ...utf8.encode(kind),
    0,
    ..._be64(id),
  ]);

  /// Seals [entries] inside an authenticated `outbox.bin` envelope.
  static Uint8List sealEntries({
    required ChatCrypto crypto,
    required SecureKey envelopeKey,
    required String host,
    required int userId,
    required List<ChatOutboxEntry> entries,
  }) {
    final plain = ChatOutboxEntry.encodeList(entries);
    try {
      return crypto.encrypt(
        plain,
        envelopeKey,
        additionalData: envelopeAad(host: host, userId: userId),
      );
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  /// Opens an authenticated `outbox.bin` envelope. Throws on authentication
  /// failure, AAD mismatch, or malformed JSON.
  static List<ChatOutboxEntry> openEntries({
    required ChatCrypto crypto,
    required SecureKey envelopeKey,
    required String host,
    required int userId,
    required Uint8List sealed,
  }) {
    final plain = crypto.decrypt(
      sealed,
      envelopeKey,
      additionalData: envelopeAad(host: host, userId: userId),
    );
    try {
      return ChatOutboxEntry.decodeList(plain);
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  /// Encodes message plaintext matching `ChatMessagesController._plaintext`
  /// (plain UTF-8 text when no attachments/reply/preview/sticker is set, else
  /// v1 JSON).
  static Uint8List encodeMessagePlaintext(
    String text, {
    List<AttachmentDescriptor> attachments = const [],
    int? replyTo,
    ChatLinkPreview? preview,
    ChatStickerItem? sticker,
    DateTime? scheduledFor,
  }) {
    final encoded =
        attachments.isEmpty &&
            replyTo == null &&
            preview == null &&
            sticker == null &&
            scheduledFor == null
        ? Uint8List.fromList(utf8.encode(text))
        : encodeAttachmentMessage(
            text,
            attachments,
            replyTo: replyTo,
            preview: preview,
            sticker: sticker,
            scheduledFor: scheduledFor,
          );
    if (encoded.length > chatAttachmentPlaintextMaxBytes) {
      encoded.fillRange(0, encoded.length, 0);
      throw const MessageException(Errors.chatMessageTooLong);
    }
    return encoded;
  }

  /// Encodes [attachments] and [caption] into v1 attachment JSON, dropping
  /// thumbnails longest-first if needed to stay within
  /// [chatAttachmentPlaintextMaxBytes], matching `prepareAttachmentMessage`.
  static Uint8List encodeAttachmentMessageToFit(
    String caption,
    List<AttachmentDescriptor> attachments, {
    int? replyTo,
    ChatLinkPreview? preview,
    DateTime? scheduledFor,
  }) {
    final current = List<AttachmentDescriptor>.of(attachments);
    while (true) {
      final encoded = encodeAttachmentMessage(
        caption,
        current,
        replyTo: replyTo,
        preview: preview,
        scheduledFor: scheduledFor,
      );
      if (encoded.length <= chatAttachmentPlaintextMaxBytes) return encoded;
      encoded.fillRange(0, encoded.length, 0);
      var longestIndex = -1;
      var longestLength = 0;
      for (var i = 0; i < current.length; i++) {
        final thumb = current[i].thumbnail;
        if (thumb != null && thumb.length > longestLength) {
          longestLength = thumb.length;
          longestIndex = i;
        }
      }
      if (longestIndex < 0) {
        throw const MessageException(Errors.chatMessageTooLong);
      }
      final dropped = current[longestIndex];
      current[longestIndex] = AttachmentDescriptor(
        id: dropped.id,
        key: dropped.key,
        nonce: dropped.nonce,
        name: dropped.name,
        mime: dropped.mime,
        size: dropped.size,
        width: dropped.width,
        height: dropped.height,
        voice: dropped.voice,
      );
    }
  }

  /// Replaces the text (or attachment caption) inside [currentPlaintext] with
  /// [newText] while preserving all attachment descriptors/keys/nonces,
  /// quote-replies, and valid link previews (#3702).
  static Uint8List editMessagePlaintext(
    Uint8List currentPlaintext,
    String newText,
  ) {
    DecodedAttachmentMessage? decoded;
    try {
      decoded = decodeAttachmentMessage(currentPlaintext);
    } on FormatException {
      decoded = null;
    }
    if (decoded == null) {
      return encodeMessagePlaintext(newText);
    }
    final preview =
        decoded.preview != null &&
            ChatLinks.firstIn(newText)?.toString() == decoded.preview!.url
        ? decoded.preview
        : null;
    return encodeMessagePlaintext(
      newText,
      attachments: decoded.attachments,
      replyTo: decoded.replyTo,
      preview: preview,
      sticker: decoded.sticker,
      scheduledFor: decoded.scheduledFor,
    );
  }

  /// Stamps [scheduledFor] into [currentPlaintext]'s encrypted v1 JSON payload
  /// when a scheduled message is delivered late (#5499), preserving all
  /// existing fields while falling back untouched if the stamped payload would
  /// exceed [chatAttachmentPlaintextMaxBytes].
  static Uint8List withScheduledFor(
    Uint8List currentPlaintext,
    DateTime scheduledFor,
  ) {
    final utcTarget = scheduledFor.toUtc();
    DecodedAttachmentMessage? decoded;
    try {
      decoded = decodeAttachmentMessage(currentPlaintext);
    } on FormatException {
      decoded = null;
    }
    if (decoded?.scheduledFor != null) {
      return Uint8List.fromList(currentPlaintext);
    }
    final encoded = decoded == null
        ? encodeAttachmentMessage(
            utf8.decode(currentPlaintext, allowMalformed: true),
            const [],
            scheduledFor: utcTarget,
          )
        : encodeAttachmentMessage(
            decoded.text,
            decoded.attachments,
            replyTo: decoded.replyTo,
            preview: decoded.preview,
            forwarded: decoded.forwarded,
            sticker: decoded.sticker,
            scheduledFor: utcTarget,
          );
    if (encoded.length > chatAttachmentPlaintextMaxBytes) {
      encoded.fillRange(0, encoded.length, 0);
      return Uint8List.fromList(currentPlaintext);
    }
    return encoded;
  }

  /// Decodes plaintext bytes into a [ChatOutboxPreview] for displaying a
  /// queued/sending/failed outbox row in memory.
  static ChatOutboxPreview decodeMessagePreview(Uint8List plaintext) {
    try {
      final decoded = decodeAttachmentMessage(plaintext);
      if (decoded != null) {
        final sticker = decoded.sticker;
        return ChatOutboxPreview(
          text: sticker != null ? 'Sticker: ${sticker.name}' : decoded.text,
          isSticker: sticker != null,
          replyTo: decoded.replyTo,
          attachmentNames: [for (final a in decoded.attachments) a.label],
        );
      }
    } on FormatException {
      // Fall through to plain UTF-8 text.
    }
    return ChatOutboxPreview(
      text: utf8.decode(plaintext, allowMalformed: true),
    );
  }

  /// Builds the channel quote-reply plaintext sent after a side-conversation
  /// reply with `alsoToChannel` succeeds (#4350).
  static Uint8List buildFollowUpPlaintext(
    Uint8List branchPlaintext,
    int rootId,
  ) {
    DateTime? scheduledFor;
    try {
      scheduledFor = decodeAttachmentMessage(branchPlaintext)?.scheduledFor;
    } on FormatException {
      scheduledFor = null;
    }
    final preview = decodeMessagePreview(branchPlaintext);
    return encodeMessagePlaintext(
      preview.text,
      replyTo: rootId,
      scheduledFor: scheduledFor,
    );
  }

  /// Extracts text suitable for returning to the channel composer draft;
  /// returns null for stickers (matching `_keepAsDraft`).
  static String? extractDraftText(Uint8List plaintext) {
    final preview = decodeMessagePreview(plaintext);
    if (preview.isSticker || preview.text.isEmpty) return null;
    return preview.text;
  }

  /// Big-endian 64-bit encoding matching `ChatCrypto._be64` (works on web).
  static List<int> _be64(int value) {
    final low = value % 0x100000000;
    final high =
        (value ~/ 0x100000000 - (value < 0 && low != 0 ? 1 : 0)) % 0x100000000;
    return [
      for (final part in [high, low])
        for (var shift = 24; shift >= 0; shift -= 8) (part >> shift) & 0xff,
    ];
  }
}
