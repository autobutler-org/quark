import 'dart:convert';
import 'dart:typed_data';

/// Lifecycle state of one message in the durable on-device chat outbox (#3702).
enum ChatOutboxState {
  /// Sealed and persisted on disk, waiting to be posted to the Quark.
  queued,

  /// Currently uploading attachments or posting over HTTP; reset to [queued]
  /// on startup after a crash or app kill (preserving persisted upload
  /// offsets).
  sending,

  /// Stopped by a permanent refusal or 7-day expiry; waits for the user to
  /// retry, edit, copy to draft, or cancel.
  failed;

  /// Parses a serialized state name, defaulting unknown values to [queued].
  static ChatOutboxState parse(Object? raw) => switch (raw) {
    'sending' => ChatOutboxState.sending,
    'failed' => ChatOutboxState.failed,
    _ => ChatOutboxState.queued,
  };
}

/// Plain-language failure category persisted on a [ChatOutboxState.failed]
/// outbox entry (#3702). Raw exception text is never stored or displayed.
enum ChatOutboxFailureKind {
  /// Ciphertext exceeded the Quark's 16 KiB limit (HTTP 413).
  tooLong,

  /// Account no longer holds `send_messages` or `attach_files` in the channel
  /// (HTTP 403).
  noPermission,

  /// Channel was deleted or the account was removed from it (HTTP 404).
  channelGone,

  /// Entry waited longer than `ChatConfig.outboxExpiry` (7 days) unconfirmed.
  expired,

  /// Nonce conflict on a distinct client message id (HTTP 409).
  conflict,

  /// Staged attachment file in app storage was removed or cannot be opened.
  attachmentMissing,

  /// Staged attachment exceeded the Quark's 4 GiB attachment limit (HTTP 413).
  attachmentTooLarge,

  /// Device did not have enough free disk space to save or send the
  /// attachment.
  lowDisk,

  /// Any other permanent refusal (HTTP 400, missing branch root, etc.).
  permanent;

  /// Parses a serialized failure kind, or null when absent or unknown.
  static ChatOutboxFailureKind? parse(Object? raw) => switch (raw) {
    'tooLong' => ChatOutboxFailureKind.tooLong,
    'noPermission' => ChatOutboxFailureKind.noPermission,
    'channelGone' => ChatOutboxFailureKind.channelGone,
    'expired' => ChatOutboxFailureKind.expired,
    'conflict' => ChatOutboxFailureKind.conflict,
    'attachmentMissing' => ChatOutboxFailureKind.attachmentMissing,
    'attachmentTooLarge' => ChatOutboxFailureKind.attachmentTooLarge,
    'lowDisk' => ChatOutboxFailureKind.lowDisk,
    'permanent' => ChatOutboxFailureKind.permanent,
    _ => null,
  };
}

/// Metadata and resume state for one sealed attachment copied into app storage
/// for an outbound message (#3702).
///
/// The attachment's file key, nonce prefix, and optional thumbnail stay inside
/// [ChatOutboxEntry.ciphertext]; only its id, display metadata, sealed byte
/// size, and upload progress are persisted alongside the entry inside the
/// authenticated `outbox.bin` envelope.
class ChatOutboxAttachment {
  /// Creates an outbox attachment descriptor.
  const ChatOutboxAttachment({
    required this.id,
    required this.name,
    required this.mime,
    required this.size,
    required this.sealedSize,
    this.uploadedBytes = 0,
    this.uploaded = false,
  });

  /// 64 lowercase hex character attachment id chosen by this device.
  final String id;

  /// Original file name for displaying while waiting.
  final String name;

  /// Media type (for example `image/jpeg`).
  final String mime;

  /// Plaintext byte size.
  final int size;

  /// Sealed ciphertext byte size copied to app storage.
  final int sealedSize;

  /// Bytes uploaded so far, persisted across interruptions and app kills so
  /// reconnects resume from where they stopped.
  final int uploadedBytes;

  /// Whether the Quark has confirmed storing this attachment.
  final bool uploaded;

  /// Returns a copy with selected upload progress fields updated.
  ChatOutboxAttachment copyWith({int? uploadedBytes, bool? uploaded}) =>
      ChatOutboxAttachment(
        id: id,
        name: name,
        mime: mime,
        size: size,
        sealedSize: sealedSize,
        uploadedBytes: uploadedBytes ?? this.uploadedBytes,
        uploaded: uploaded ?? this.uploaded,
      );

  /// Serializes this attachment metadata for the encrypted outbox envelope.
  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'mime': mime,
    'size': size,
    'sealedSize': sealedSize,
    if (uploadedBytes > 0) 'uploadedBytes': uploadedBytes,
    if (uploaded) 'uploaded': true,
  };

  /// Parses one serialized outbox attachment, or throws [FormatException].
  static ChatOutboxAttachment fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final name = json['name'];
    final mime = json['mime'];
    final size = json['size'];
    final sealedSize = json['sealedSize'];
    if (id is! String ||
        id.isEmpty ||
        name is! String ||
        mime is! String ||
        size is! num ||
        sealedSize is! num) {
      throw const FormatException('invalid chat outbox attachment');
    }
    final sealedInt = sealedSize.toInt();
    final uploadedInt = ((json['uploadedBytes'] as num?)?.toInt() ?? 0).clamp(
      0,
      sealedInt < 0 ? 0 : sealedInt,
    );
    return ChatOutboxAttachment(
      id: id,
      name: name,
      mime: mime,
      size: size.toInt(),
      sealedSize: sealedInt,
      uploadedBytes: uploadedInt,
      uploaded: json['uploaded'] == true,
    );
  }
}

/// One queued, sending, or failed outbound chat message persisted in the
/// durable on-device outbox (#3702).
///
/// Only channel-key [ciphertext] and routing/attachment progress metadata are
/// serialized to disk inside the store's authenticated envelope; message
/// plaintext never sits on disk.
class ChatOutboxEntry {
  /// Creates an outbox entry.
  const ChatOutboxEntry({
    required this.clientMessageId,
    required this.channelId,
    required this.keyVersion,
    required this.ciphertext,
    required this.writtenAt,
    this.scheduledFor,
    this.rootId,
    this.alsoToChannel = false,
    this.followUpClientMessageId,
    this.attachments = const [],
    this.state = ChatOutboxState.queued,
    this.failureKind,
    this.attempts = 0,
    this.nextAttemptAt,
  });

  /// 128-bit random hex id, unique per send and preserved across restarts,
  /// retries, edits while waiting, and key-rotation re-encryptions (#3531).
  final String clientMessageId;

  /// Target channel id.
  final int channelId;

  /// Parent channel message id when this is a side-conversation reply (#4345),
  /// or null for a channel message.
  final int? rootId;

  /// Whether storing this branch reply also enqueues a channel quote-reply
  /// (#4350) under [followUpClientMessageId].
  final bool alsoToChannel;

  /// Pre-assigned 128-bit client message id for the channel quote-reply when
  /// [alsoToChannel] is true.
  final String? followUpClientMessageId;

  /// Sealed attachments copied into app storage for this message, in message
  /// order. Empty for text/sticker messages.
  final List<ChatOutboxAttachment> attachments;

  /// Channel key version [ciphertext] was sealed under.
  final int keyVersion;

  /// `nonce(24) || XChaCha20-Poly1305` ciphertext under the channel key — the
  /// exact bytes posted to `POST /api/v1/chat/channels/{id}/messages`.
  final Uint8List ciphertext;

  /// Device UTC timestamp when the user tapped Send, used for display and
  /// 7-day expiry only.
  final DateTime writtenAt;

  /// Optional device UTC timestamp before which this entry stays waiting on the
  /// device without flushing to the Quark (#5499).
  final DateTime? scheduledFor;

  /// Current lifecycle state of this entry.
  final ChatOutboxState state;

  /// Reason this entry stopped when [state] is [ChatOutboxState.failed].
  final ChatOutboxFailureKind? failureKind;

  /// Consecutive transient failure count, used for exponential backoff.
  final int attempts;

  /// Earliest UTC time the flusher may try this entry again (backoff or
  /// slow-mode `Retry-After` deadline).
  final DateTime? nextAttemptAt;

  /// Format version of the JSON payload stored inside `outbox.bin`.
  ///
  /// Kept at 1 with additive optional fields (`attachments`) so existing
  /// `outbox.bin` files upgrade seamlessly across app updates.
  static const int formatVersion = 1;

  /// Whether this entry carries one or more staged attachments.
  bool get hasAttachments => attachments.isNotEmpty;

  /// Whether this entry was scheduled to deliver later (#5499).
  bool get isScheduled => scheduledFor != null;

  /// Attachment ids in message order for `POST .../messages` `attachmentIds`.
  List<String> get attachmentIds => [for (final a in attachments) a.id];

  /// Total sealed attachment bytes staged for this entry.
  int get totalAttachmentSealedBytes =>
      attachments.fold(0, (sum, a) => sum + a.sealedSize);

  /// Total attachment bytes uploaded so far (counting completed attachments as
  /// their full [ChatOutboxAttachment.sealedSize]).
  int get totalAttachmentUploadedBytes => attachments.fold(
    0,
    (sum, a) => sum + (a.uploaded ? a.sealedSize : a.uploadedBytes),
  );

  /// Whether all staged attachments for this entry have finished uploading.
  bool get allAttachmentsUploaded => attachments.every((a) => a.uploaded);

  /// Returns a copy with selected fields replaced.
  ChatOutboxEntry copyWith({
    int? keyVersion,
    Uint8List? ciphertext,
    DateTime? writtenAt,
    DateTime? scheduledFor,
    bool clearScheduledFor = false,
    List<ChatOutboxAttachment>? attachments,
    ChatOutboxState? state,
    ChatOutboxFailureKind? failureKind,
    bool clearFailureKind = false,
    int? attempts,
    DateTime? nextAttemptAt,
    bool clearNextAttemptAt = false,
  }) => ChatOutboxEntry(
    clientMessageId: clientMessageId,
    channelId: channelId,
    rootId: rootId,
    alsoToChannel: alsoToChannel,
    followUpClientMessageId: followUpClientMessageId,
    attachments: attachments ?? this.attachments,
    keyVersion: keyVersion ?? this.keyVersion,
    ciphertext: ciphertext ?? this.ciphertext,
    writtenAt: writtenAt ?? this.writtenAt,
    scheduledFor: clearScheduledFor
        ? null
        : (scheduledFor ?? this.scheduledFor),
    state: state ?? this.state,
    failureKind: clearFailureKind ? null : (failureKind ?? this.failureKind),
    attempts: attempts ?? this.attempts,
    nextAttemptAt: clearNextAttemptAt
        ? null
        : (nextAttemptAt ?? this.nextAttemptAt),
  );

  /// Serializes this entry for the encrypted outbox envelope.
  Map<String, Object?> toJson() => {
    'clientMessageId': clientMessageId,
    'channelId': channelId,
    if (rootId != null) 'rootId': rootId,
    if (alsoToChannel) 'alsoToChannel': true,
    if (followUpClientMessageId != null)
      'followUpClientMessageId': followUpClientMessageId,
    if (attachments.isNotEmpty)
      'attachments': [for (final a in attachments) a.toJson()],
    'keyVersion': keyVersion,
    'ciphertext': base64Encode(ciphertext),
    'writtenAt': writtenAt.toUtc().toIso8601String(),
    if (scheduledFor != null)
      'scheduledFor': scheduledFor!.toUtc().toIso8601String(),
    'state': state.name,
    if (failureKind != null) 'failureKind': failureKind!.name,
    if (attempts > 0) 'attempts': attempts,
    if (nextAttemptAt != null)
      'nextAttemptAt': nextAttemptAt!.toUtc().toIso8601String(),
  };

  /// Parses one serialized outbox entry, or throws [FormatException] if invalid.
  static ChatOutboxEntry fromJson(Map<String, dynamic> json) {
    final clientMessageId = json['clientMessageId'];
    final channelId = json['channelId'];
    final keyVersion = json['keyVersion'];
    final ciphertext = json['ciphertext'];
    final writtenAt = json['writtenAt'];
    if (clientMessageId is! String ||
        clientMessageId.isEmpty ||
        channelId is! num ||
        keyVersion is! num ||
        ciphertext is! String ||
        writtenAt is! String) {
      throw const FormatException('invalid chat outbox entry');
    }
    final nextAttemptRaw = json['nextAttemptAt'];
    final scheduledForRaw = json['scheduledFor'];
    final rawAttachments = json['attachments'];
    final attachments = <ChatOutboxAttachment>[];
    if (rawAttachments != null) {
      if (rawAttachments is! List) {
        throw const FormatException('invalid chat outbox attachments');
      }
      for (final raw in rawAttachments) {
        if (raw is! Map<String, dynamic>) {
          throw const FormatException('invalid chat outbox attachment');
        }
        attachments.add(ChatOutboxAttachment.fromJson(raw));
      }
    }
    return ChatOutboxEntry(
      clientMessageId: clientMessageId,
      channelId: channelId.toInt(),
      rootId: (json['rootId'] as num?)?.toInt(),
      alsoToChannel: json['alsoToChannel'] == true,
      followUpClientMessageId: json['followUpClientMessageId'] is String
          ? json['followUpClientMessageId'] as String
          : null,
      attachments: List.unmodifiable(attachments),
      keyVersion: keyVersion.toInt(),
      ciphertext: base64Decode(ciphertext),
      writtenAt: DateTime.parse(writtenAt).toUtc(),
      scheduledFor: scheduledForRaw is String
          ? DateTime.parse(scheduledForRaw).toUtc()
          : null,
      state: ChatOutboxState.parse(json['state']),
      failureKind: ChatOutboxFailureKind.parse(json['failureKind']),
      attempts: (json['attempts'] as num?)?.toInt() ?? 0,
      nextAttemptAt: nextAttemptRaw is String
          ? DateTime.parse(nextAttemptRaw).toUtc()
          : null,
    );
  }

  /// Encodes [entries] as UTF-8 JSON bytes ready for the store AEAD envelope.
  static Uint8List encodeList(List<ChatOutboxEntry> entries) =>
      Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'version': formatVersion,
            'entries': [for (final entry in entries) entry.toJson()],
          }),
        ),
      );

  /// Decodes UTF-8 JSON bytes produced by [encodeList]. Throws
  /// [FormatException] when the payload is malformed or has an unknown version.
  static List<ChatOutboxEntry> decodeList(Uint8List bytes) {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic> ||
        decoded['version'] != formatVersion ||
        decoded['entries'] is! List) {
      throw const FormatException('invalid chat outbox payload');
    }
    return [
      for (final raw in decoded['entries'] as List)
        if (raw is Map<String, dynamic>)
          ChatOutboxEntry.fromJson(raw)
        else
          throw const FormatException('invalid chat outbox row'),
    ];
  }
}

/// Thrown when enqueuing another message would exceed the platform outbox
/// entry or byte ceiling.
class ChatOutboxFullException implements Exception {
  /// Creates the capacity exception.
  const ChatOutboxFullException();

  @override
  String toString() => 'ChatOutboxFullException';
}

/// Thrown when an attachment exceeds the Quark or platform offline size limit
/// (#3702).
class ChatOutboxAttachmentTooLargeException implements Exception {
  /// Creates the attachment size exception.
  const ChatOutboxAttachmentTooLargeException({
    this.maxBytes,
    this.isWebLimit = false,
  });

  /// Applicable byte ceiling, for diagnostics.
  final int? maxBytes;

  /// Whether this hit the browser `sessionStorage` ceiling rather than the
  /// Quark's 4 GiB attachment cap.
  final bool isWebLimit;

  @override
  String toString() =>
      'ChatOutboxAttachmentTooLargeException(maxBytes=$maxBytes, '
      'isWebLimit=$isWebLimit)';
}

/// Thrown when a message carries more than `ChatConfig.maxAttachmentsPerMessage`
/// files (#3702).
class ChatOutboxTooManyAttachmentsException implements Exception {
  /// Creates the attachment count exception.
  const ChatOutboxTooManyAttachmentsException({this.maxCount});

  /// Applicable per-message cap, for diagnostics.
  final int? maxCount;

  @override
  String toString() =>
      'ChatOutboxTooManyAttachmentsException(maxCount=$maxCount)';
}

/// Thrown when the device lacks sufficient free storage space to copy a queued
/// attachment into app storage (#3702).
class ChatOutboxLowDiskException implements Exception {
  /// Creates the low-disk exception.
  const ChatOutboxLowDiskException({this.requiredBytes, this.availableBytes});

  /// Bytes needed (attachment size plus headroom), for diagnostics.
  final int? requiredBytes;

  /// Available free bytes reported by the platform, for diagnostics.
  final int? availableBytes;

  @override
  String toString() =>
      'ChatOutboxLowDiskException(required=$requiredBytes, '
      'available=$availableBytes)';
}

/// Thrown when a queued attachment file is no longer present in app storage
/// when the outbox attempts to upload it (#3702).
class ChatOutboxAttachmentMissingException implements Exception {
  /// Creates the missing-attachment exception for [attachmentId].
  const ChatOutboxAttachmentMissingException(this.attachmentId);

  /// The missing 64-character hex attachment id.
  final String attachmentId;

  @override
  String toString() => 'ChatOutboxAttachmentMissingException($attachmentId)';
}
