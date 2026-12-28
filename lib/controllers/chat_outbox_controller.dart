import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:quark/controllers/chat_messages_controller.dart';
import 'package:quark/controllers/chat_channel_keys_controller.dart';
import 'package:quark/controllers/chat_keys_controller.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/models/chat_link_preview.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/models/chat_outbox_entry.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/chat_attachment_message.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/chat_messages_service.dart';
import 'package:quark/services/chat_outbox_codec.dart';
import 'package:quark/services/chat_video_thumbnail.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/chat_config.dart';
import 'package:quark/utils/chat_outbox_engine.dart';
import 'package:quark/utils/chat_outbox_storage.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:sodium/sodium_sumo.dart';

/// Posts one sealed chat message to the Quark.
typedef ChatOutboxPostMessageFn =
    Future<ChatMessage> Function(
      int channelId,
      int keyVersion,
      Uint8List ciphertext, {
      String? clientMessageId,
      List<String>? attachmentIds,
      int? rootId,
    });

/// Uploads one attachment's sealed ciphertext to the Quark.
typedef ChatOutboxPutAttachmentFn =
    Future<int> Function(int channelId, String id, Object body);

/// One plaintext file submitted to [ChatOutboxController.enqueueAttachments].
class ChatOutboxAttachmentInput {
  /// Creates an attachment input.
  const ChatOutboxAttachmentInput({
    required this.name,
    required this.mime,
    required this.bytes,
    this.thumbnail,
    this.voice,
  });

  /// Original file name.
  final String name;

  /// Media type (for example `image/jpeg`).
  final String mime;

  /// Plaintext file bytes to seal under a fresh per-file key before copying
  /// sealed ciphertext to app storage.
  final Uint8List bytes;

  /// Optional pre-rendered thumbnail bytes (omitted or auto-generated for
  /// video when null).
  final Uint8List? thumbnail;

  /// What makes this a voice message (#5837), or null for any other file.
  final ChatVoiceItem? voice;
}

/// Result of sealing one attachment input into its descriptor and ciphertext
/// stream before copying into app storage.
class ChatOutboxSealedAttachment {
  /// Creates a sealed attachment payload.
  const ChatOutboxSealedAttachment({
    required this.descriptor,
    required this.sealedSize,
    required this.openSealedStream,
  });

  /// Attachment descriptor embedded inside the encrypted message JSON.
  final AttachmentDescriptor descriptor;

  /// Total sealed ciphertext bytes produced by [openSealedStream].
  final int sealedSize;

  /// Opens a stream of the sealed attachment ciphertext chunks.
  final Stream<List<int>> Function() openSealedStream;
}

/// Seals one [ChatOutboxAttachmentInput] under a fresh per-file key.
typedef ChatOutboxSealAttachmentFn =
    Future<ChatOutboxSealedAttachment> Function(
      ChatOutboxAttachmentInput input,
    );

/// App-scoped durable chat outbox controller (#3702).
///
/// Owns the per-`(host, userId)` encrypted outbox file (`outbox.bin` on native,
/// `sessionStorage` on web) and copied sealed attachment ciphertext files,
/// persists entries before the composer clears, recovers crash-interrupted
/// `sending` entries (and partial attachment upload offsets) back to `queued`
/// on restart, supports cancel and edit-while-waiting, tracks session delivery
/// receipts for plain-word `"Sent"` marks, and flushes in strict per-channel
/// FIFO order across reconnects, foreground resumes, channel-key grants, and
/// channel switches without depending on which channel is currently open.
///
/// Every collaborator has an injectable constructor parameter defaulting to
/// the real app service/controller so tests run deterministically with fakes.
class ChatOutboxController extends ChangeNotifier
    with SafeNotifier, WidgetsBindingObserver {
  /// Builds an outbox controller. Call [start] once at app startup (or in
  /// tests that exercise lifecycle/reconnect triggers).
  ChatOutboxController({
    ChatOutboxStorage? storage,
    ChatIdentity? Function()? identity,
    ChatCrypto? Function()? crypto,
    String? Function()? host,
    int? Function()? userId,
    String? Function()? sessionToken,
    ChatOutboxPostMessageFn? postMessage,
    ChatOutboxPutAttachmentFn? putAttachment,
    ChatOutboxUploadAttachmentFn? uploadAttachment,
    ChatOutboxSealAttachmentFn? sealAttachment,
    Future<Uint8List?> Function(String name, Uint8List bytes)?
    renderVideoThumbnail,
    Future<bool> Function(int channelId)? ensureKeys,
    SecureKey? Function(int channelId, int version)? keyFor,
    int Function(int channelId)? currentVersion,
    bool Function(int channelId)? isChannelWaiting,
    bool Function(int channelId)? hasKeyMismatch,
    ConnectionMode? Function()? connectionMode,
    Listenable? connectionChanges,
    Listenable? keyChanges,
    Listenable? sessionChanges,
    Stream<void>? reconnects,
    DateTime Function()? now,
    ChatOutboxScheduleFn? schedule,
    String Function()? newClientMessageId,
    ChatOutboxSealFn? sealPlaintext,
    ChatOutboxOpenFn? openCiphertext,
    Uint8List Function(Uint8List branchPlaintext, int rootId)?
    buildFollowUpPlaintext,
    String? Function(Uint8List plaintext)? extractDraftText,
    int? minFreeDiskBytes,
    int? maxAttachmentBytes,
    bool observeLifecycle = true,
  }) : _storage = storage ?? chatOutboxStorage,
       _identity = identity ?? (() => ChatKeysController.instance.identity),
       _crypto = crypto ?? (() => ChatKeysController.instance.crypto),
       _host = host ?? (() => ChatKeysController.instance.identityHost),
       _userId = userId ?? (() => AppSettings.instance.userId.value),
       _sessionToken =
           sessionToken ?? (() => AppSettings.instance.sessionToken),
       _postMessage = postMessage ?? ChatMessagesService.postMessage,
       _putAttachment = putAttachment ?? ChatMessagesService.putAttachment,
       _uploadAttachmentOverride = uploadAttachment,
       _sealAttachmentOverride = sealAttachment,
       _renderVideoThumbnail = renderVideoThumbnail ?? chatVideoThumbnail,
       _ensureKeys =
           ensureKeys ?? ChatChannelKeysController.instance.ensureKeys,
       _keyFor = keyFor ?? ChatChannelKeysController.instance.keyFor,
       _currentVersion =
           currentVersion ?? ChatChannelKeysController.instance.currentVersion,
       _isChannelWaiting =
           isChannelWaiting ?? ChatChannelKeysController.instance.isWaiting,
       _hasKeyMismatch =
           hasKeyMismatch ?? ChatChannelKeysController.instance.hasKeyMismatch,
       _connectionMode =
           connectionMode ?? (() => ConnectionController.instance.mode),
       _connectionChanges = connectionChanges ?? ConnectionController.instance,
       _keyChanges =
           keyChanges ??
           Listenable.merge([
             ChatKeysController.instance,
             ChatChannelKeysController.instance,
           ]),
       _sessionChanges =
           sessionChanges ?? AppSettings.instance.sessionTokenNotifier,
       _reconnectStream = reconnects ?? EventsService.instance.reconnects,
       _now = now ?? (() => DateTime.now().toUtc()),
       _schedule = schedule,
       _newClientMessageId = newClientMessageId,
       _sealOverride = sealPlaintext,
       _openOverride = openCiphertext,
       _buildFollowUpPlaintext =
           buildFollowUpPlaintext ?? ChatOutboxCodec.buildFollowUpPlaintext,
       _extractDraftText = extractDraftText ?? ChatOutboxCodec.extractDraftText,
       _observeLifecycle = observeLifecycle {
    final effectiveStorage = _storage;
    _engine = ChatOutboxEngine(
      sealPlaintext: _seal,
      openCiphertext: _open,
      postMessage:
          ({
            required channelId,
            required keyVersion,
            required ciphertext,
            required clientMessageId,
            attachmentIds,
            rootId,
          }) => _postMessage(
            channelId,
            keyVersion,
            ciphertext,
            clientMessageId: clientMessageId,
            attachmentIds: attachmentIds,
            rootId: rootId,
          ),
      uploadAttachment: _uploadAttachmentOverride ?? _defaultUploadAttachment,
      checkFreeSpace: _storage.availableSpaceBytes,
      stageAttachment: _stageAttachmentFile,
      attachmentSize: _stagedAttachmentSize,
      openAttachment: _openStagedAttachment,
      deleteAttachment: _deleteStagedAttachment,
      listAttachments: _listStagedAttachments,
      ensureKeys: _ensureChannelKeys,
      currentKeyVersion: _currentVersion,
      classifyError: classifySendError,
      loadEntries: _loadPersistedEntries,
      saveEntries: _savePersistedEntries,
      buildFollowUpPlaintext: _buildFollowUpPlaintext,
      extractDraftText: _extractDraftText,
      stampScheduledPlaintext: ChatOutboxCodec.withScheduledFor,
      isChannelWaiting: _isChannelWaiting,
      hasKeyMismatch: _hasKeyMismatch,
      isOnline: () => _connectionMode() != ConnectionMode.offline,
      isUnlocked: () => _isOpenForCurrentScope,
      now: _now,
      schedule: _schedule,
      newClientMessageId: _newClientMessageId,
      onStored: _handleStored,
      onChanged: notifyListeners,
      maxEntries: effectiveStorage.isWeb
          ? ChatConfig.outboxMaxEntriesWeb
          : ChatConfig.outboxMaxEntriesNative,
      maxBytes: effectiveStorage.isWeb ? 0 : ChatConfig.outboxMaxBytesNative,
      maxAttachmentBytes:
          maxAttachmentBytes ??
          (effectiveStorage.isWeb
              ? ChatConfig.outboxAttachmentMaxBytesWeb
              : ChatConfig.maxAttachmentBytes),
      maxAttachmentsPerMessage: ChatConfig.maxAttachmentsPerMessage,
      minFreeDiskBytes:
          minFreeDiskBytes ??
          (effectiveStorage.isWeb ? 0 : ChatConfig.outboxMinFreeDiskBytes),
      isWebStorage: effectiveStorage.isWeb,
    );
  }

  /// The app's shared outbox controller.
  static final ChatOutboxController instance = ChatOutboxController();

  final ChatOutboxStorage _storage;
  final ChatIdentity? Function() _identity;
  final ChatCrypto? Function() _crypto;
  final String? Function() _host;
  final int? Function() _userId;
  final String? Function() _sessionToken;
  final ChatOutboxPostMessageFn _postMessage;
  final ChatOutboxPutAttachmentFn _putAttachment;
  final ChatOutboxUploadAttachmentFn? _uploadAttachmentOverride;
  final ChatOutboxSealAttachmentFn? _sealAttachmentOverride;
  final Future<Uint8List?> Function(String name, Uint8List bytes)
  _renderVideoThumbnail;
  final Future<bool> Function(int channelId) _ensureKeys;
  final SecureKey? Function(int channelId, int version) _keyFor;
  final int Function(int channelId) _currentVersion;
  final bool Function(int channelId) _isChannelWaiting;
  final bool Function(int channelId) _hasKeyMismatch;
  final ConnectionMode? Function() _connectionMode;
  final Listenable _connectionChanges;
  final Listenable _keyChanges;
  final Listenable _sessionChanges;
  final Stream<void> _reconnectStream;
  final DateTime Function() _now;
  final ChatOutboxScheduleFn? _schedule;
  final String Function()? _newClientMessageId;
  final ChatOutboxSealFn? _sealOverride;
  final ChatOutboxOpenFn? _openOverride;
  final Uint8List Function(Uint8List branchPlaintext, int rootId)
  _buildFollowUpPlaintext;
  final String? Function(Uint8List plaintext) _extractDraftText;
  final bool _observeLifecycle;

  late final ChatOutboxEngine _engine;
  final StreamController<ChatMessage> _storedController =
      StreamController<ChatMessage>.broadcast();

  /// Bounded in-memory receipts for messages stored by this outbox during the
  /// current session (`messageId -> (writtenAt, sentAt, scheduledFor)`), used
  /// to show the plain-word `"Sent"` (or delayed / late-scheduled) delivery
  /// mark.
  final LinkedHashMap<
    int,
    ({DateTime writtenAt, DateTime sentAt, DateTime? scheduledFor})
  >
  _deliveryReceipts = LinkedHashMap();

  /// In-memory fallback attachment store used only when durable storage is
  /// unavailable (for example a Linux desktop with no keyring or fake-override
  /// tests with no opened scope).
  final Map<String, Uint8List> _memoryAttachments = {};

  StreamSubscription<void>? _reconnectSub;
  bool _started = false;
  bool _isStorageAvailable = true;
  ChatIdentity? _openedIdentity;
  String? _openHost;
  int? _openUserId;
  SecureKey? _envelopeKey;
  ConnectionMode? _lastMode;
  Future<void>? _hydrating;

  /// Broadcast stream of server-confirmed messages stored by this outbox so
  /// any open timeline inserts them immediately without waiting for SSE.
  Stream<ChatMessage> get storedMessages => _storedController.stream;

  /// All unsent entries across every channel in compose order.
  List<ChatOutboxEntry> get entries => _engine.entries;

  /// Total number of unsent entries across all channels.
  int get pendingCount => _engine.pendingCount;

  /// Whether durable on-device storage (`flutter_secure_storage` / disk or
  /// `sessionStorage`) is available for the active session. When false, the
  /// outbox falls back to an in-memory queue and UI displays
  /// [Errors.chatOutboxStorageUnavailable].
  bool get isStorageAvailable => _isStorageAvailable;

  /// Whether this outbox persists in browser `sessionStorage` (web).
  bool get isWebStorage => _storage.isWeb;

  /// Whether the outbox has an active unlocked scope (either real crypto
  /// identity or fake seal/open overrides in tests).
  bool get _isOpenForCurrentScope =>
      _sealOverride != null || _openedIdentity != null;

  /// Unsent entries for [channelId], scoped to [rootId] (null for channel
  /// messages, non-null for a side conversation), oldest first.
  List<ChatOutboxEntry> entriesFor(int channelId, {int? rootId}) =>
      _engine.entriesFor(channelId, rootId: rootId);

  /// Plain-word delivery mark for stored [messageId] (`"Sent"`,
  /// `"Written 2:14 PM · Sent 3:02 PM"` when delayed > 1 minute, or
  /// `"Scheduled 21:00 · Sent 07:10"` when a scheduled message sent late), or
  /// null if not delivered by this session's outbox.
  String? deliveryLabelFor(int messageId) {
    final receipt = _deliveryReceipts[messageId];
    if (receipt == null) return null;
    final scheduledFor = receipt.scheduledFor;
    if (scheduledFor != null) {
      if (receipt.sentAt.difference(scheduledFor) >=
          ChatConfig.scheduledLateThreshold) {
        return Errors.chatScheduledSentLate(
          _format24Clock(scheduledFor.toLocal()),
          _format24Clock(receipt.sentAt.toLocal()),
        );
      }
      return Errors.chatOutboxSent;
    }
    if (receipt.sentAt.difference(receipt.writtenAt) >
        const Duration(minutes: 1)) {
      return Errors.chatOutboxSentDelayed(
        _formatLocalClock(receipt.writtenAt.toLocal()),
        _formatLocalClock(receipt.sentAt.toLocal()),
      );
    }
    return Errors.chatOutboxSent;
  }

  /// Whether [clientMessageId] is currently uploading staged attachments and
  /// can still be canceled cleanly before posting.
  bool isUploadingAttachments(String clientMessageId) =>
      _engine.isUploadingAttachments(clientMessageId);

  /// Starts listening for chat unlock/lock, reconnects, reachability changes,
  /// sign-outs, and foreground resumes. Safe to call once at startup.
  void start() {
    if (_started) return;
    _started = true;
    _lastMode = _connectionMode();
    _keyChanges.addListener(_onKeysChanged);
    _connectionChanges.addListener(_onConnectionChanged);
    _sessionChanges.addListener(_onSessionChanged);
    _reconnectSub = _reconnectStream.listen(
      (_) => unawaited(_engine.flush(clearPauses: true)),
    );
    if (_observeLifecycle) {
      WidgetsBinding.instance.addObserver(this);
    }
    _onKeysChanged();
  }

  /// Hydrates the outbox explicitly for tests using fake seal/open overrides.
  @visibleForTesting
  Future<void> hydrateForTesting() => _engine.hydrate();

  /// Encodes, seals, and persists one outbound message in [channelId] (or its
  /// side conversation [rootId]) before returning, then begins flushing when
  /// online.
  ///
  /// Throws [ChatOutboxFullException] when the outbox ceiling is reached,
  /// [MessageException] when the message exceeds the 16 KiB ciphertext cap, or
  /// [StateError] when the channel has no key yet.
  Future<ChatOutboxEntry> enqueueText({
    required int channelId,
    required String text,
    int? replyTo,
    int? rootId,
    bool alsoToChannel = false,
    ChatLinkPreview? preview,
    ChatStickerItem? sticker,
    DateTime? scheduledFor,
  }) async {
    await _hydrating;
    // Ensure the channel key is loaded when online and not yet cached in
    // memory, so the very first send in a freshly opened channel succeeds.
    if (_currentVersion(channelId) <= 0 &&
        _connectionMode() != ConnectionMode.offline) {
      await _ensureChannelKeys(channelId);
    }
    final plaintext = ChatOutboxCodec.encodeMessagePlaintext(
      text,
      replyTo: replyTo,
      preview: preview,
      sticker: sticker,
    );
    try {
      return await _engine.enqueue(
        channelId: channelId,
        plaintext: plaintext,
        rootId: rootId,
        alsoToChannel: alsoToChannel,
        scheduledFor: scheduledFor,
      );
    } finally {
      plaintext.fillRange(0, plaintext.length, 0);
    }
  }

  /// Seals [files] under fresh per-file keys, copies their sealed ciphertext
  /// into app storage (checking size limits and free disk space first), seals
  /// the message JSON with [caption] under [channelId]'s channel key, persists
  /// `outbox.bin` before returning, and begins uploading/posting when online.
  Future<ChatOutboxEntry> enqueueAttachments({
    required int channelId,
    required List<ChatOutboxAttachmentInput> files,
    String caption = '',
    int? replyTo,
    int? rootId,
    bool alsoToChannel = false,
    ChatLinkPreview? preview,
    DateTime? scheduledFor,
  }) async {
    if (files.isEmpty) {
      return enqueueText(
        channelId: channelId,
        text: caption,
        replyTo: replyTo,
        rootId: rootId,
        alsoToChannel: alsoToChannel,
        preview: preview,
        scheduledFor: scheduledFor,
      );
    }
    await _hydrating;
    if (files.length > _engine.maxAttachmentsPerMessage) {
      throw ChatOutboxTooManyAttachmentsException(
        maxCount: _engine.maxAttachmentsPerMessage,
      );
    }
    var estimatedSealedTotal = 0;
    for (final file in files) {
      final sealedSize = ChatOutboxCodec.sealedAttachmentLength(
        file.bytes.length,
      );
      if (sealedSize > _engine.maxAttachmentBytes) {
        throw ChatOutboxAttachmentTooLargeException(
          maxBytes: _engine.maxAttachmentBytes,
          isWebLimit: _storage.isWeb,
        );
      }
      estimatedSealedTotal += sealedSize;
    }
    final available = await _storage.availableSpaceBytes();
    final requiredBytes = estimatedSealedTotal + _engine.minFreeDiskBytes;
    if (available != null && available < requiredBytes) {
      throw ChatOutboxLowDiskException(
        requiredBytes: requiredBytes,
        availableBytes: available,
      );
    }

    if (_currentVersion(channelId) <= 0 &&
        _connectionMode() != ConnectionMode.offline) {
      await _ensureChannelKeys(channelId);
    }

    final sealedList = <ChatOutboxSealedAttachment>[];
    final descriptors = <AttachmentDescriptor>[];
    try {
      for (final file in files) {
        final sealed = await _sealAttachment(file);
        sealedList.add(sealed);
        descriptors.add(sealed.descriptor);
      }
      final plaintext = ChatOutboxCodec.encodeAttachmentMessageToFit(
        caption,
        descriptors,
        replyTo: replyTo,
        preview: preview,
      );
      try {
        return await _engine.enqueueWithAttachments(
          channelId: channelId,
          plaintext: plaintext,
          rootId: rootId,
          alsoToChannel: alsoToChannel,
          scheduledFor: scheduledFor,
          attachments: [
            for (final sealed in sealedList)
              ChatOutboxStagedAttachment(
                metadata: ChatOutboxAttachment(
                  id: sealed.descriptor.id,
                  name: sealed.descriptor.name,
                  mime: sealed.descriptor.mime,
                  size: sealed.descriptor.size,
                  sealedSize: sealed.sealedSize,
                ),
                openSealedStream: sealed.openSealedStream,
              ),
          ],
        );
      } finally {
        plaintext.fillRange(0, plaintext.length, 0);
      }
    } finally {
      for (final descriptor in descriptors) {
        descriptor.key.fillRange(0, descriptor.key.length, 0);
        descriptor.nonce.fillRange(0, descriptor.nonce.length, 0);
      }
    }
  }

  /// Attempts to flush every eligible channel's queue now.
  Future<void> flush({bool clearPauses = false}) async {
    await _hydrating;
    await _engine.flush(clearPauses: clearPauses);
  }

  /// Moves failed entry [clientMessageId] back to the tail of its channel's
  /// queue and triggers a flush.
  Future<void> retry(String clientMessageId) => _engine.retry(clientMessageId);

  /// Cancels queued, failed, or attachment-uploading entry [clientMessageId]
  /// and deletes any staged attachment files from app storage.
  Future<bool> cancel(String clientMessageId) =>
      _engine.cancel(clientMessageId);

  /// Clears a scheduled entry's future delivery time and flushes it now
  /// (#5499).
  Future<bool> sendScheduledNow(String clientMessageId) =>
      _engine.sendScheduledNow(clientMessageId);

  /// Discards queued or failed entry [clientMessageId] without sending it and
  /// deletes any staged attachment files.
  Future<bool> discard(String clientMessageId) =>
      _engine.discard(clientMessageId);

  /// Updates a waiting or failed entry's text/caption in place without losing
  /// its queue slot, `clientMessageId`, or staged attachments (#3702).
  ///
  /// Returns false if the entry is already sending or no longer present.
  Future<bool> editWaiting({
    required String clientMessageId,
    required String text,
  }) => _engine.editWaiting(
    clientMessageId: clientMessageId,
    transformPlaintext: (current) =>
        ChatOutboxCodec.editMessagePlaintext(current, text),
  );

  /// Decrypts [clientMessageId]'s text for returning to the composer draft
  /// (null for stickers) and deletes the entry and staged attachments from the
  /// outbox.
  Future<String?> copyToDraft(String clientMessageId) =>
      _engine.takeForDraft(clientMessageId);

  /// Removes every outbox entry and staged attachment belonging to [channelId]
  /// (for example when the user leaves or deletes a channel).
  Future<void> clearChannel(int channelId) => _engine.clearChannel(channelId);

  /// Opens [entry]'s ciphertext in memory for display. Never persists
  /// plaintext. Returns null if the channel key is unavailable.
  ChatOutboxPreview? previewFor(ChatOutboxEntry entry) {
    final plain = _open(
      channelId: entry.channelId,
      keyVersion: entry.keyVersion,
      ciphertext: entry.ciphertext,
      rootId: entry.rootId,
    );
    if (plain == null) return null;
    try {
      return ChatOutboxCodec.decodeMessagePreview(plain);
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  /// Maps [entry] into a presentational [ChatOutboxItem] with plain-language
  /// copy from [Errors].
  ChatOutboxItem itemFor(
    ChatOutboxEntry entry, {
    List<String> keyMismatchNames = const [],
    String Function(String text)? shown,
  }) {
    final preview = previewFor(entry);
    final written = preview?.text ?? '';
    final text = shown?.call(written) ?? written;
    final canCopyToDraft =
        preview != null && !preview.isSticker && !entry.hasAttachments;
    final canEdit = preview != null && !preview.isSticker;
    final currentNow = _now();
    final scheduledFor = entry.scheduledFor;
    final scheduledLabel = scheduledFor == null
        ? null
        : Errors.chatOutboxScheduledFor(
            QuarkChatScheduleSheet.formatTarget(
              scheduledFor.toLocal(),
              now: currentNow.toLocal(),
            ),
          );
    final age = currentNow.difference(entry.writtenAt);
    final writtenLabel =
        scheduledLabel ??
        (age > const Duration(minutes: 1)
            ? 'Written ${_formatLocalClock(entry.writtenAt.toLocal())}'
            : null);
    final attachmentBadges = [
      for (final (index, att) in entry.attachments.indexed)
        ChatOutboxAttachmentBadge(
          id: att.id,
          name: preview?.attachmentNames.elementAtOrNull(index) ?? att.name,
          sizeLabel: _formatByteSize(att.size),
          progress: att.sealedSize > 0 && att.uploadedBytes > 0 && !att.uploaded
              ? (att.uploadedBytes / att.sealedSize).clamp(0.0, 1.0)
              : null,
          isUploaded: att.uploaded,
        ),
    ];
    final totalSealed = entry.totalAttachmentSealedBytes;
    final totalUploaded = entry.totalAttachmentUploadedBytes;
    final uploadProgress =
        entry.hasAttachments && !entry.allAttachmentsUploaded && totalSealed > 0
        ? (totalUploaded / totalSealed).clamp(0.0, 1.0)
        : null;

    if (entry.state == ChatOutboxState.sending) {
      final statusLabel = entry.hasAttachments && !entry.allAttachmentsUploaded
          ? Errors.chatOutboxUploadingAttachment(
              percent: uploadProgress == null
                  ? null
                  : (uploadProgress * 100).round(),
            )
          : Errors.chatOutboxSending;
      return ChatOutboxItem(
        id: entry.clientMessageId,
        text: text,
        state: ChatOutboxItemState.sending,
        statusLabel: statusLabel,
        canCopyToDraft: false,
        canEdit: false,
        attachments: attachmentBadges,
        uploadProgress: uploadProgress,
      );
    }
    if (entry.state == ChatOutboxState.failed) {
      final failureKind = entry.failureKind ?? ChatOutboxFailureKind.permanent;
      final canRetry =
          failureKind != ChatOutboxFailureKind.attachmentMissing &&
          failureKind != ChatOutboxFailureKind.attachmentTooLarge;
      return ChatOutboxItem(
        id: entry.clientMessageId,
        text: text,
        state: ChatOutboxItemState.failed,
        error: Errors.chatOutboxFailure(failureKind),
        writtenLabel: writtenLabel,
        canCopyToDraft: canCopyToDraft,
        canEdit: canEdit && failureKind != ChatOutboxFailureKind.channelGone,
        canRetry: canRetry,
        attachments: attachmentBadges,
      );
    }
    if (keyMismatchNames.isNotEmpty) {
      return ChatOutboxItem(
        id: entry.clientMessageId,
        text: text,
        state: ChatOutboxItemState.paused,
        statusLabel: Errors.chatOutboxPausedKeyMismatch(keyMismatchNames),
        writtenLabel: writtenLabel,
        canCopyToDraft: canCopyToDraft,
        canEdit: canEdit,
        attachments: attachmentBadges,
      );
    }
    if (_isChannelWaiting(entry.channelId)) {
      return ChatOutboxItem(
        id: entry.clientMessageId,
        text: text,
        state: ChatOutboxItemState.paused,
        statusLabel: Errors.chatOutboxPausedWaitingForKey,
        writtenLabel: writtenLabel,
        canCopyToDraft: canCopyToDraft,
        canEdit: canEdit,
        attachments: attachmentBadges,
      );
    }
    if (!_isOpenForCurrentScope) {
      return ChatOutboxItem(
        id: entry.clientMessageId,
        text: text,
        state: ChatOutboxItemState.paused,
        statusLabel: Errors.chatOutboxPausedLocked,
        writtenLabel: writtenLabel,
        canCopyToDraft: false,
        canEdit: false,
        attachments: attachmentBadges,
      );
    }
    if (scheduledFor != null && currentNow.isBefore(scheduledFor)) {
      return ChatOutboxItem(
        id: entry.clientMessageId,
        text: text,
        state: ChatOutboxItemState.scheduled,
        statusLabel: scheduledLabel!,
        canSendNow: true,
        canCopyToDraft: canCopyToDraft,
        canEdit: canEdit,
        attachments: attachmentBadges,
      );
    }
    return ChatOutboxItem(
      id: entry.clientMessageId,
      text: text,
      state: ChatOutboxItemState.queued,
      statusLabel: Errors.chatOutboxWaiting,
      writtenLabel: writtenLabel,
      canCopyToDraft: canCopyToDraft,
      canEdit: canEdit,
      attachments: attachmentBadges,
    );
  }

  /// Classifies a send/upload/ensureKeys error into transient-hold vs
  /// permanent-fail.
  static ChatOutboxErrorClassification classifySendError(
    Object error,
    ChatOutboxEntry entry,
  ) {
    if (error is ChatOutboxAttachmentMissingException) {
      return const ChatOutboxErrorClassification(
        ChatOutboxErrorClass.permanent,
        failureKind: ChatOutboxFailureKind.attachmentMissing,
      );
    }
    if (error is ChatOutboxLowDiskException) {
      return const ChatOutboxErrorClassification(
        ChatOutboxErrorClass.permanent,
        failureKind: ChatOutboxFailureKind.lowDisk,
      );
    }
    if (error is ChatOutboxAttachmentTooLargeException) {
      return const ChatOutboxErrorClassification(
        ChatOutboxErrorClass.permanent,
        failureKind: ChatOutboxFailureKind.attachmentTooLarge,
      );
    }
    if (error is UnauthorizedException) {
      return const ChatOutboxErrorClassification(
        ChatOutboxErrorClass.transientAuth,
      );
    }
    if (isQuarkUnreachableError(error)) {
      return const ChatOutboxErrorClassification(
        ChatOutboxErrorClass.transientNetwork,
      );
    }
    if (error is ChatPostException) {
      return _classifyStatus(
        error.statusCode,
        entry,
        retryAfter: error.retryAfter,
        serverMessage: error.serverMessage,
      );
    }
    if (error is ApiException) {
      return _classifyStatus(error.statusCode, entry);
    }
    if (error is MessageException) {
      return ChatOutboxErrorClassification(
        ChatOutboxErrorClass.permanent,
        failureKind: error.message == Errors.chatMessageTooLong
            ? ChatOutboxFailureKind.tooLong
            : ChatOutboxFailureKind.permanent,
      );
    }
    return const ChatOutboxErrorClassification(
      ChatOutboxErrorClass.transientNetwork,
    );
  }

  static ChatOutboxErrorClassification _classifyStatus(
    int statusCode,
    ChatOutboxEntry entry, {
    Duration? retryAfter,
    String? serverMessage,
  }) {
    final lower = serverMessage?.toLowerCase() ?? '';
    if (statusCode == 401) {
      return const ChatOutboxErrorClassification(
        ChatOutboxErrorClass.transientAuth,
      );
    }
    if (statusCode == 429) {
      if (retryAfter != null) {
        return ChatOutboxErrorClassification(
          ChatOutboxErrorClass.transientChannelSlowMode,
          retryAfter: retryAfter,
        );
      }
      return const ChatOutboxErrorClassification(
        ChatOutboxErrorClass.transientGlobalRateLimit,
      );
    }
    if (statusCode >= 500) {
      return const ChatOutboxErrorClassification(
        ChatOutboxErrorClass.transientServer,
      );
    }
    if (statusCode == 413) {
      final isAttachmentLimit =
          entry.hasAttachments && lower.contains('attachment');
      return ChatOutboxErrorClassification(
        ChatOutboxErrorClass.permanent,
        failureKind: isAttachmentLimit
            ? ChatOutboxFailureKind.attachmentTooLarge
            : ChatOutboxFailureKind.tooLong,
      );
    }
    if (statusCode == 403) {
      return const ChatOutboxErrorClassification(
        ChatOutboxErrorClass.permanent,
        failureKind: ChatOutboxFailureKind.noPermission,
      );
    }
    if (statusCode == 404) {
      if (entry.hasAttachments && lower.contains('attachment')) {
        return const ChatOutboxErrorClassification(
          ChatOutboxErrorClass.attachmentNotFoundOnServer,
          failureKind: ChatOutboxFailureKind.permanent,
        );
      }
      final isChannelGone = entry.rootId == null || lower.contains('channel');
      if (isChannelGone) {
        return const ChatOutboxErrorClassification(
          ChatOutboxErrorClass.permanentChannelGone,
          failureKind: ChatOutboxFailureKind.channelGone,
        );
      }
      return const ChatOutboxErrorClassification(
        ChatOutboxErrorClass.permanent,
        failureKind: ChatOutboxFailureKind.permanent,
      );
    }
    if (statusCode == 409) {
      if (entry.hasAttachments && lower.contains('attachment')) {
        return const ChatOutboxErrorClassification(
          ChatOutboxErrorClass.attachmentAlreadyExists,
        );
      }
      return const ChatOutboxErrorClassification(
        ChatOutboxErrorClass.permanent,
        failureKind: ChatOutboxFailureKind.conflict,
      );
    }
    return const ChatOutboxErrorClassification(
      ChatOutboxErrorClass.permanent,
      failureKind: ChatOutboxFailureKind.permanent,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !isDisposed) {
      unawaited(flush(clearPauses: true));
    }
  }

  @override
  void dispose() {
    if (_started) {
      _keyChanges.removeListener(_onKeysChanged);
      _connectionChanges.removeListener(_onConnectionChanged);
      _sessionChanges.removeListener(_onSessionChanged);
      _reconnectSub?.cancel();
      if (_observeLifecycle) {
        WidgetsBinding.instance.removeObserver(this);
      }
    }
    _closeScope();
    _engine.dispose();
    unawaited(_storedController.close());
    super.dispose();
  }

  Future<ChatOutboxSealedAttachment> _sealAttachment(
    ChatOutboxAttachmentInput input,
  ) async {
    final override = _sealAttachmentOverride;
    if (override != null) return override(input);

    final crypto = _crypto();
    if (crypto == null) throw StateError('chat is locked');

    Uint8List? thumbnail = input.thumbnail;
    if (thumbnail == null) {
      final type = input.mime.split(';').first.trim().toLowerCase();
      if (type.startsWith('video/')) {
        try {
          final rendered = await _renderVideoThumbnail(input.name, input.bytes);
          if (rendered != null && rendered.isNotEmpty) {
            thumbnail = rendered;
          }
        } on Object {
          thumbnail = null;
        }
      }
    }

    final size = await ChatMessagesController.sizeForSend(
      input.mime,
      input.bytes,
      thumbnail,
    );

    final fileKey = crypto.newAttachmentKey();
    final nonce = crypto.newAttachmentNoncePrefix();
    final id = newChatAttachmentId(crypto);
    final sealedSize = ChatOutboxCodec.sealedAttachmentLength(
      input.bytes.length,
    );
    final rawKey = fileKey.extractBytes();
    final descriptor = AttachmentDescriptor(
      id: id,
      key: rawKey,
      nonce: nonce,
      name: input.name,
      mime: input.mime,
      size: input.bytes.length,
      thumbnail: thumbnail,
      width: size?.width,
      height: size?.height,
      voice: input.voice,
    );

    Stream<List<int>> openSealedStream() async* {
      final streamKey = crypto.sodium.secureCopy(rawKey);
      try {
        yield* crypto.sealAttachment(
          key: streamKey,
          noncePrefix: nonce,
          input: _plaintextSlices(input.bytes),
          totalBytes: input.bytes.length,
        );
      } finally {
        streamKey.dispose();
      }
    }

    fileKey.dispose();
    return ChatOutboxSealedAttachment(
      descriptor: descriptor,
      sealedSize: sealedSize,
      openSealedStream: openSealedStream,
    );
  }

  static Stream<List<int>> _plaintextSlices(Uint8List bytes) async* {
    const chunk = ChatCrypto.attachmentChunkBytes;
    for (var offset = 0; offset < bytes.length; offset += chunk) {
      final end = offset + chunk < bytes.length ? offset + chunk : bytes.length;
      yield Uint8List.sublistView(bytes, offset, end);
    }
  }

  Future<ChatOutboxUploadResult> _defaultUploadAttachment({
    required int channelId,
    required String attachmentId,
    required int offset,
    required int totalBytes,
    required Stream<List<int>> Function(int startOffset) openStream,
    required Future<void> Function(int uploadedBytes) onProgress,
    required bool Function() isCanceled,
  }) async {
    // Current Quark attachment route `PUT /api/v1/chat/channels/{id}/attachments/{attachmentId}`
    // stores the whole sealed ciphertext atomically (and answers 409 Conflict
    // if this random 256-bit attachment id is already stored). Stream directly
    // from app storage without buffering the file in memory.
    var sent = 0;
    Stream<List<int>> trackedStream() async* {
      await for (final chunk in openStream(0)) {
        if (isCanceled()) break;
        yield chunk;
        sent += chunk.length;
      }
    }

    try {
      await _putAttachment(channelId, attachmentId, trackedStream());
      if (isCanceled()) {
        return ChatOutboxUploadResult(uploadedBytes: sent, completed: false);
      }
      await onProgress(totalBytes);
      return ChatOutboxUploadResult(uploadedBytes: totalBytes, completed: true);
    } on ApiException catch (e) {
      if (e.statusCode == 409) {
        return ChatOutboxUploadResult(
          uploadedBytes: totalBytes,
          completed: true,
          alreadyExists: true,
        );
      }
      rethrow;
    }
  }

  Future<void> _stageAttachmentFile(
    String attachmentId,
    Stream<List<int>> sealedStream,
  ) async {
    final host = _openHost;
    final userId = _openUserId;
    if (host == null || userId == null || !_isStorageAvailable) {
      final builder = BytesBuilder(copy: false);
      await for (final chunk in sealedStream) {
        builder.add(chunk);
      }
      _memoryAttachments[attachmentId] = builder.takeBytes();
      return;
    }
    final wrote = await _storage.writeAttachment(
      host,
      userId,
      attachmentId,
      sealedStream,
    );
    if (!wrote) {
      throw const ChatOutboxLowDiskException();
    }
  }

  Future<int?> _stagedAttachmentSize(String attachmentId) async {
    final host = _openHost;
    final userId = _openUserId;
    if (host == null || userId == null || !_isStorageAvailable) {
      return _memoryAttachments[attachmentId]?.length;
    }
    return _storage.attachmentSize(host, userId, attachmentId);
  }

  Future<Stream<List<int>>?> _openStagedAttachment(
    String attachmentId, {
    int start = 0,
  }) async {
    final host = _openHost;
    final userId = _openUserId;
    if (host == null || userId == null || !_isStorageAvailable) {
      final bytes = _memoryAttachments[attachmentId];
      if (bytes == null) return null;
      final clamped = start.clamp(0, bytes.length);
      return _memorySlices(bytes, clamped);
    }
    return _storage.openAttachment(host, userId, attachmentId, start: start);
  }

  static Stream<List<int>> _memorySlices(Uint8List bytes, int start) async* {
    const chunk = ChatConfig.outboxUploadChunkBytes;
    for (var offset = start; offset < bytes.length; offset += chunk) {
      final end = offset + chunk < bytes.length ? offset + chunk : bytes.length;
      yield Uint8List.sublistView(bytes, offset, end);
    }
  }

  Future<void> _deleteStagedAttachment(String attachmentId) async {
    _memoryAttachments.remove(attachmentId);
    final host = _openHost;
    final userId = _openUserId;
    if (host != null && userId != null) {
      await _storage.deleteAttachment(host, userId, attachmentId);
    }
  }

  Future<List<String>> _listStagedAttachments() async {
    final host = _openHost;
    final userId = _openUserId;
    if (host == null || userId == null || !_isStorageAvailable) {
      return _memoryAttachments.keys.toList();
    }
    return _storage.listAttachmentIds(host, userId);
  }

  Uint8List _seal({
    required int channelId,
    required int keyVersion,
    required Uint8List plaintext,
    int? rootId,
  }) {
    final override = _sealOverride;
    if (override != null) {
      return override(
        channelId: channelId,
        keyVersion: keyVersion,
        plaintext: plaintext,
        rootId: rootId,
      );
    }
    final crypto = _crypto();
    final key = _keyFor(channelId, keyVersion);
    if (crypto == null || key == null) {
      throw StateError('missing key v$keyVersion for channel $channelId');
    }
    return crypto.encrypt(
      plaintext,
      key,
      additionalData: crypto.messageAad(
        channelId: channelId,
        keyVersion: keyVersion,
        rootId: rootId,
      ),
    );
  }

  Uint8List? _open({
    required int channelId,
    required int keyVersion,
    required Uint8List ciphertext,
    int? rootId,
  }) {
    final override = _openOverride;
    if (override != null) {
      return override(
        channelId: channelId,
        keyVersion: keyVersion,
        ciphertext: ciphertext,
        rootId: rootId,
      );
    }
    final crypto = _crypto();
    final key = _keyFor(channelId, keyVersion);
    if (crypto == null || key == null) return null;
    try {
      return crypto.decrypt(
        ciphertext,
        key,
        additionalData: crypto.messageAad(
          channelId: channelId,
          keyVersion: keyVersion,
          rootId: rootId,
        ),
      );
    } on Object catch (e) {
      debugPrint(
        '[chat_outbox_controller.dart] failed to open outbox entry in '
        'channel $channelId: $e',
      );
      return null;
    }
  }

  Future<int> _ensureChannelKeys(int channelId) async {
    await _ensureKeys(channelId);
    return _currentVersion(channelId);
  }

  Future<List<ChatOutboxEntry>> _loadPersistedEntries() async {
    final host = _openHost;
    final userId = _openUserId;
    final crypto = _crypto();
    final envelopeKey = _envelopeKey;
    if (host == null ||
        userId == null ||
        crypto == null ||
        envelopeKey == null) {
      return const [];
    }
    final sealed = await _storage.read(host, userId);
    if (sealed == null) return const [];
    try {
      return ChatOutboxCodec.openEntries(
        crypto: crypto,
        envelopeKey: envelopeKey,
        host: host,
        userId: userId,
        sealed: sealed,
      );
    } catch (e) {
      // Any file that fails AEAD authentication or decode is deleted so the
      // outbox recovers cleanly without crashing.
      debugPrint('[chat_outbox_controller.dart] corrupt outbox deleted: $e');
      await _storage.forget(host, userId);
      return const [];
    }
  }

  Future<void> _savePersistedEntries(List<ChatOutboxEntry> entries) async {
    final host = _openHost;
    final userId = _openUserId;
    final crypto = _crypto();
    final envelopeKey = _envelopeKey;
    if (host == null ||
        userId == null ||
        crypto == null ||
        envelopeKey == null) {
      return;
    }
    final sealed = ChatOutboxCodec.sealEntries(
      crypto: crypto,
      envelopeKey: envelopeKey,
      host: host,
      userId: userId,
      entries: entries,
    );
    final persisted = await _storage.write(host, userId, sealed);
    if (!persisted && _isStorageAvailable) {
      _isStorageAvailable = false;
      notifyListeners();
    }
  }

  void _handleStored(ChatOutboxEntry entry, Object? stored) {
    if (stored is ChatMessage) {
      _recordDeliveryReceipt(
        stored.id,
        writtenAt: entry.writtenAt,
        sentAt: stored.createdAt.toUtc(),
        scheduledFor: entry.scheduledFor,
      );
      if (!_storedController.isClosed) {
        _storedController.add(stored);
      }
    }
  }

  void _recordDeliveryReceipt(
    int messageId, {
    required DateTime writtenAt,
    required DateTime sentAt,
    DateTime? scheduledFor,
  }) {
    _deliveryReceipts.remove(messageId);
    _deliveryReceipts[messageId] = (
      writtenAt: writtenAt,
      sentAt: sentAt,
      scheduledFor: scheduledFor,
    );
    while (_deliveryReceipts.length > ChatConfig.outboxMaxDeliveryReceipts) {
      _deliveryReceipts.remove(_deliveryReceipts.keys.first);
    }
  }

  void _onKeysChanged() {
    final identity = _identity();
    final host = _host();
    final userId = _userId();
    final sameScope =
        identical(identity, _openedIdentity) &&
        host == _openHost &&
        userId == _openUserId;
    if (sameScope) {
      // Channel keys or key-mismatch state may have changed; try flushing.
      if (identity != null && _engine.pendingCount > 0) {
        unawaited(flush());
      }
      return;
    }
    _closeScope();
    _openedIdentity = identity;
    if (identity != null && host != null && userId != null) {
      _hydrating = _openScope(identity, host, userId);
      unawaited(_hydrating);
    }
  }

  Future<void> _openScope(
    ChatIdentity identity,
    String host,
    int userId,
  ) async {
    final crypto = _crypto();
    if (crypto == null) return;
    bool superseded() =>
        isDisposed ||
        !identical(_openedIdentity, identity) ||
        _host() != host ||
        _userId() != userId;
    try {
      var encoded = await _storage.readKey(host, userId);
      if (superseded()) return;
      if (encoded == null) {
        encoded = base64Encode(
          crypto.sodium.randombytes.buf(ChatOutboxCodec.deviceKeyBytes),
        );
        await _storage.writeKey(host, userId, encoded);
        if (superseded()) return;
      }
      final key = ChatOutboxCodec.deriveEnvelopeKey(
        crypto,
        identity,
        base64Decode(encoded),
      );
      if (superseded()) {
        key.dispose();
        return;
      }
      _envelopeKey?.dispose();
      _envelopeKey = key;
      _openHost = host;
      _openUserId = userId;
      _isStorageAvailable = true;
      await _engine.hydrate();
      if (superseded()) return;
      if (_engine.pendingCount > 0 &&
          _connectionMode() != ConnectionMode.offline) {
        unawaited(_engine.flush());
      }
      notifyListeners();
    } catch (e) {
      debugPrint(
        '[chat_outbox_controller.dart] durable storage unavailable, '
        'falling back to session memory: $e',
      );
      if (superseded()) return;
      _openHost = host;
      _openUserId = userId;
      _isStorageAvailable = false;
      notifyListeners();
    }
  }

  void _closeScope() {
    _envelopeKey?.dispose();
    _envelopeKey = null;
    _openedIdentity = null;
    _openHost = null;
    _openUserId = null;
    _deliveryReceipts.clear();
    _memoryAttachments.clear();
    _engine.resetMemory();
  }

  void _onConnectionChanged() {
    final mode = _connectionMode();
    final wasOffline = _lastMode == ConnectionMode.offline;
    _lastMode = mode;
    if (mode != null && mode != ConnectionMode.offline) {
      if (wasOffline || _engine.pendingCount > 0) {
        unawaited(flush(clearPauses: true));
      }
    }
  }

  void _onSessionChanged() {
    if (_sessionToken() != null) return;
    final host = _openHost ?? _host();
    final userId = _openUserId ?? _userId();
    _closeScope();
    if (host != null && userId != null) {
      unawaited(_storage.forget(host, userId));
    }
  }

  static String _format24Clock(DateTime local) =>
      '${local.hour.toString().padLeft(2, '0')}:'
      '${local.minute.toString().padLeft(2, '0')}';

  static String _formatLocalClock(DateTime local) {
    final hour12 = local.hour % 12 == 0 ? 12 : local.hour % 12;
    final minute = local.minute.toString().padLeft(2, '0');
    final period = local.hour >= 12 ? 'PM' : 'AM';
    return '$hour12:$minute $period';
  }

  static String _formatByteSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(bytes < 10 * 1024 ? 1 : 0)} KB';
    }
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}
