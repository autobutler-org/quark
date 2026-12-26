import 'dart:convert';
import 'dart:typed_data';

import 'package:quark/models/file_node.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/utils/files_route_path_utils.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One standing resource row attached to a chat channel as the Quark stores
/// and serves it (#5537, #5538).
///
/// [ciphertext] and [nonce] hold the XChaCha20-Poly1305 sealed
/// [ChatChannelResourcePayload] under [keyVersion], so the Quark never sees
/// plaintext paths, album IDs, or labels.
class ChatChannelResource {
  /// Builds a stored channel resource row.
  const ChatChannelResource({
    required this.id,
    required this.channelId,
    required this.keyVersion,
    required this.ciphertext,
    required this.nonce,
    required this.createdAt,
    this.addedBy = 0,
    this.addedByName = '',
    this.signature,
    this.signingPubKey,
  });

  /// Resource row id.
  final int id;

  /// Channel id this resource is attached to.
  final int channelId;

  /// Account id (or pseudonym in an anonymous channel) that attached it; 0
  /// once deleted.
  final int addedBy;

  /// Username (or alias in an anonymous channel) of the attacher; empty once
  /// deleted.
  final String addedByName;

  /// Channel symmetric key version [ciphertext] was sealed under.
  final int keyVersion;

  /// XChaCha20-Poly1305 ciphertext (encrypted payload + 16-byte tag).
  final Uint8List ciphertext;

  /// 24-byte XChaCha20-Poly1305 nonce.
  final Uint8List nonce;

  /// Optional 64-byte Ed25519 signature by the attacher's signing key.
  final Uint8List? signature;

  /// Optional 32-byte Ed25519 public key that produced [signature].
  final Uint8List? signingPubKey;

  /// When the resource was attached to the channel.
  final DateTime createdAt;

  /// Parses one entry of `GET /api/v1/chat/channels/{id}/resources` or
  /// `POST /api/v1/chat/channels/{id}/resources`.
  factory ChatChannelResource.fromJson(Map<String, dynamic> json) =>
      ChatChannelResource(
        id: (json['id'] as num).toInt(),
        channelId: (json['channelId'] as num).toInt(),
        addedBy: (json['addedBy'] as num?)?.toInt() ?? 0,
        addedByName: json['addedByName'] as String? ?? '',
        keyVersion: (json['keyVersion'] as num).toInt(),
        ciphertext: base64Decode(json['ciphertext'] as String),
        nonce: base64Decode(json['nonce'] as String),
        signature: switch (json['signature']) {
          final String s when s.isNotEmpty => base64Decode(s),
          _ => null,
        },
        signingPubKey: switch (json['signingPubKey']) {
          final String s when s.isNotEmpty => base64Decode(s),
          _ => null,
        },
        createdAt: DateTime.parse(json['createdAt'] as String),
      );
}

/// The client-encrypted reference inside a [ChatChannelResource]'s ciphertext
/// (#5538): `{ "v": 1, "kind": ..., "path": ..., "serial": ..., "albumId": ..., "label": ... }`.
class ChatChannelResourcePayload {
  /// Builds a resource reference payload.
  const ChatChannelResourcePayload({
    required this.kind,
    required this.label,
    this.path,
    this.serial = '',
    this.albumId,
    this.version = currentVersion,
  });

  /// Payload format version.
  static const int currentVersion = 1;

  /// Maximum display label characters kept after decoding untrusted plaintext.
  static const int maxLabelChars = 200;

  /// Format version (`1`).
  final int version;

  /// What kind of Quark item this resource points at (`doc`, `sheet`,
  /// `folder`, `file`, or `album`).
  final ChatChannelResourceKind kind;

  /// Display title sealed inside the ciphertext.
  final String label;

  /// Relative Files path for `doc`, `sheet`, `folder`, or `file`; null for
  /// `album`.
  final String? path;

  /// Optional external drive serial for a Files item (`''` for built-in).
  final String serial;

  /// Photo album id for `album`; null for Files items.
  final int? albumId;

  /// Builds a payload from a picked [FileNode] in Files.
  factory ChatChannelResourcePayload.fromFileNode(FileNode node) {
    final cleanPath = node.apiPath;
    if (node.isDir) {
      return ChatChannelResourcePayload(
        kind: ChatChannelResourceKind.folder,
        path: cleanPath,
        serial: node.deviceSerial,
        label: node.name.trim().isNotEmpty ? node.name.trim() : cleanPath,
      );
    }
    return ChatChannelResourcePayload.fromFilePath(
      cleanPath,
      serial: node.deviceSerial,
      name: node.name,
    );
  }

  /// Builds a payload from a Files path (such as an exported poll `.qsheet`).
  factory ChatChannelResourcePayload.fromFilePath(
    String filePath, {
    String serial = '',
    String? name,
  }) {
    final cleanPath = filePath.trim().replaceAll(RegExp(r'^/+|/+$'), '');
    final baseName = (name != null && name.trim().isNotEmpty)
        ? name.trim()
        : cleanPath.split('/').last;
    final detected = fileKindForName(baseName);
    final kind = switch (detected) {
      FileKind.qdoc => ChatChannelResourceKind.doc,
      FileKind.qsheet => ChatChannelResourceKind.sheet,
      _ => ChatChannelResourceKind.file,
    };
    final cleanLabel = switch (kind) {
      ChatChannelResourceKind.doc => fileNameWithoutExtension(
        baseName,
        '.qdoc',
      ),
      ChatChannelResourceKind.sheet => fileNameWithoutExtension(
        baseName,
        '.qsheet',
      ),
      _ => baseName,
    };
    return ChatChannelResourcePayload(
      kind: kind,
      path: cleanPath,
      serial: serial,
      label: cleanLabel.isEmpty ? baseName : cleanLabel,
    );
  }

  /// Builds a payload from a picked [PhotoAlbum].
  factory ChatChannelResourcePayload.fromAlbum(PhotoAlbum album) =>
      ChatChannelResourcePayload(
        kind: ChatChannelResourceKind.album,
        albumId: album.id,
        label: album.name.trim(),
      );

  /// Encodes this payload as UTF-8 JSON bytes ready for `ChatCrypto`.
  Uint8List encode() => Uint8List.fromList(utf8.encode(jsonEncode(toJson())));

  /// JSON object representation.
  Map<String, dynamic> toJson() => {
    'v': version,
    'kind': kind.name,
    if (path != null && path!.isNotEmpty) 'path': path,
    if (serial.isNotEmpty) 'serial': serial,
    if (albumId != null) 'albumId': albumId,
    'label': label,
  };

  /// Decodes and sanitizes untrusted decrypted bytes, returning null if
  /// malformed or unrecognized.
  static ChatChannelResourcePayload? tryDecode(Uint8List plain) {
    try {
      final decoded = jsonDecode(utf8.decode(plain));
      if (decoded is! Map<String, dynamic>) return null;
      final v = (decoded['v'] as num?)?.toInt();
      if (v != currentVersion) return null;
      final kindName = decoded['kind'];
      if (kindName is! String) return null;
      final kind = switch (kindName) {
        'doc' => ChatChannelResourceKind.doc,
        'sheet' => ChatChannelResourceKind.sheet,
        'folder' => ChatChannelResourceKind.folder,
        'file' => ChatChannelResourceKind.file,
        'album' => ChatChannelResourceKind.album,
        _ => null,
      };
      if (kind == null) return null;
      final rawLabel = (decoded['label'] as String? ?? '')
          .replaceAll(RegExp(r'[\x00-\x1F\x7F]'), ' ')
          .trim();
      if (rawLabel.isEmpty) return null;
      final label = rawLabel.length > maxLabelChars
          ? rawLabel.substring(0, maxLabelChars)
          : rawLabel;

      if (kind == ChatChannelResourceKind.album) {
        final albumId = (decoded['albumId'] as num?)?.toInt();
        if (albumId == null || albumId <= 0) return null;
        return ChatChannelResourcePayload(
          kind: kind,
          albumId: albumId,
          label: label,
        );
      }

      final rawPath = (decoded['path'] as String? ?? '').trim().replaceAll(
        RegExp(r'^/+|/+$'),
        '',
      );
      if (rawPath.isEmpty && kind != ChatChannelResourceKind.folder) {
        return null;
      }
      final serial = (decoded['serial'] as String? ?? '').trim();
      return ChatChannelResourcePayload(
        kind: kind,
        path: rawPath,
        serial: serial,
        label: label,
      );
    } on Object {
      return null;
    }
  }
}
