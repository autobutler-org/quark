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
  });

  /// Display text for the outbox row.
  final String text;

  /// Whether the entry is a bundled sticker (omitted from Copy to draft).
  final bool isSticker;

  /// Quoted message id if this entry is a quote-reply, or null.
  final int? replyTo;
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
///   UTF-8 text or v1 JSON envelope for quote-replies, previews, and stickers)
///   sealed under the channel key with `ChatCrypto.messageAad`.
abstract final class ChatOutboxCodec {
  /// Byte length of the random per-device key stored in the platform keystore.
  static const int deviceKeyBytes = 32;

  static const String _storeKeyDomain = 'quark-chat-store-key-v1';
  static const String _storeAadDomain = 'quark-chat-store-v1';
  static const String _outboxKind = 'outbox';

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
      Uint8List.fromList([
        ...utf8.encode(_storeAadDomain),
        0,
        ...sha256.convert(utf8.encode(host)).bytes,
        ..._be64(userId),
        ...utf8.encode(_outboxKind),
        0,
        ..._be64(0),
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
  /// (plain UTF-8 text when no reply/preview/sticker is set, else v1 JSON).
  static Uint8List encodeMessagePlaintext(
    String text, {
    int? replyTo,
    ChatLinkPreview? preview,
    ChatStickerItem? sticker,
  }) {
    final encoded = replyTo == null && preview == null && sticker == null
        ? Uint8List.fromList(utf8.encode(text))
        : encodeAttachmentMessage(
            text,
            const [],
            replyTo: replyTo,
            preview: preview,
            sticker: sticker,
          );
    if (encoded.length > chatAttachmentPlaintextMaxBytes) {
      encoded.fillRange(0, encoded.length, 0);
      throw const MessageException(Errors.chatMessageTooLong);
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
    final preview = decodeMessagePreview(branchPlaintext);
    return encodeMessagePlaintext(preview.text, replyTo: rootId);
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
