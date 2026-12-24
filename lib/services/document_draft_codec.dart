import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:quark/models/document_draft.dart';
import 'package:sodium/sodium_sumo.dart';

/// Seals and opens the document drafts kept on this device (#5390).
///
/// Everything hangs off a random 32-byte device key, one per Quark and
/// account, kept in the platform keystore. HMAC-SHA256 under it gives the
/// XChaCha20-Poly1305 key a draft is sealed with and the file name a draft is
/// stored under, so a name can't be guessed back to a document without the
/// keystore.
///
/// A sealed draft is `nonce || ciphertext`, authenticated against its Quark,
/// account, drive and path, so a file copied to another account's folder or
/// renamed to another document's does not open.
abstract final class DocumentDraftCodec {
  /// The length of the device key.
  static const int deviceKeyBytes = 32;

  static const String _sealDomain = 'quark-document-draft-seal-v1';
  static const String _nameDomain = 'quark-document-draft-name-v1';
  static const String _aadDomain = 'quark-document-draft-v1';

  /// What a Quark's address or an account's name goes by on disk and in the
  /// authenticated data: the first 128 bits of its SHA-256, in hex.
  static String scopeId(String value) =>
      sha256.convert(utf8.encode(value)).toString().substring(0, 32);

  /// The name the draft of the document at [path] on drive [serial] is stored
  /// under, in hex.
  static String draftId(Uint8List deviceKey, String path, String? serial) =>
      Hmac(
        sha256,
        deviceKey,
      ).convert(_joined([_nameDomain, ..._location(path, serial)])).toString();

  /// Seals [draft] for the account [accountId] on the Quark [hostId], both
  /// from [scopeId].
  static Uint8List seal(
    SodiumSumo sodium,
    Uint8List deviceKey, {
    required String hostId,
    required String accountId,
    required DocumentDraft draft,
  }) {
    final header = utf8.encode(
      jsonEncode({
        'path': draft.path,
        'serial': ?draft.serial,
        'baseSha256': ?draft.baseSha256,
        'writtenAt': draft.writtenAt.millisecondsSinceEpoch,
      }),
    );
    final plain = Uint8List(4 + header.length + draft.bytes.length)
      ..buffer.asByteData().setUint32(0, header.length)
      ..setAll(4, header)
      ..setAll(4 + header.length, draft.bytes);
    final aead = sodium.crypto.aeadXChaCha20Poly1305IETF;
    final nonce = sodium.randombytes.buf(aead.nonceBytes);
    final key = _sealKey(sodium, deviceKey);
    try {
      final sealed = aead.encrypt(
        message: plain,
        nonce: nonce,
        key: key,
        additionalData: _aad(
          hostId,
          accountId,
          draftId(deviceKey, draft.path, draft.serial),
        ),
      );
      return (BytesBuilder(copy: false)
            ..add(nonce)
            ..add(sealed))
          .takeBytes();
    } finally {
      key.dispose();
      plain.fillRange(0, plain.length, 0);
    }
  }

  /// Opens a draft stored as [id] for [accountId] on [hostId]. Throws when it
  /// is damaged, or was sealed for anything else.
  static DocumentDraft open(
    SodiumSumo sodium,
    Uint8List deviceKey, {
    required String hostId,
    required String accountId,
    required String id,
    required Uint8List sealed,
  }) {
    final aead = sodium.crypto.aeadXChaCha20Poly1305IETF;
    if (sealed.length < aead.nonceBytes + aead.aBytes) {
      throw const FormatException('draft is too short');
    }
    final key = _sealKey(sodium, deviceKey);
    final Uint8List plain;
    try {
      plain = aead.decrypt(
        cipherText: Uint8List.sublistView(sealed, aead.nonceBytes),
        nonce: Uint8List.sublistView(sealed, 0, aead.nonceBytes),
        key: key,
        additionalData: _aad(hostId, accountId, id),
      );
    } finally {
      key.dispose();
    }
    final bodyStart = 4 + ByteData.sublistView(plain).getUint32(0);
    final header =
        jsonDecode(utf8.decode(Uint8List.sublistView(plain, 4, bodyStart)))
            as Map<String, dynamic>;
    return DocumentDraft(
      path: header['path'] as String,
      serial: header['serial'] as String?,
      baseSha256: header['baseSha256'] as String?,
      writtenAt: DateTime.fromMillisecondsSinceEpoch(
        header['writtenAt'] as int,
      ),
      bytes: Uint8List.sublistView(plain, bodyStart),
    );
  }

  static SecureKey _sealKey(SodiumSumo sodium, Uint8List deviceKey) {
    final derived = Uint8List.fromList(
      Hmac(sha256, deviceKey).convert(utf8.encode(_sealDomain)).bytes,
    );
    try {
      return sodium.secureCopy(derived);
    } finally {
      derived.fillRange(0, derived.length, 0);
    }
  }

  /// [id] stands for the drive and path: it is their HMAC.
  static Uint8List _aad(String hostId, String accountId, String id) =>
      _joined([_aadDomain, hostId, accountId, id]);

  static List<String> _location(String path, String? serial) => [
    serial == null ? 'internal' : 'serial',
    serial ?? '',
    path,
  ];

  /// Joins [parts] so that no two lists give the same bytes.
  static Uint8List _joined(List<String> parts) =>
      utf8.encode(jsonEncode(parts));
}
