import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:quark/controllers/chat_channel_keys_controller.dart';
import 'package:quark/controllers/chat_keys_controller.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/models/chat_link_preview.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/models/chat_outbox_entry.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/chat_crypto.dart';
import 'package:quark/services/chat_messages_service.dart';
import 'package:quark/services/chat_outbox_codec.dart';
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
      int? rootId,
    });

/// App-scoped durable chat outbox controller (#3702).
///
/// Owns the per-`(host, userId)` encrypted outbox file (`outbox.bin` on native,
/// `sessionStorage` on web), persists sealed channel-key ciphertext before the
/// composer clears, recovers any crash-interrupted `sending` entries back to
/// `queued` on restart, and flushes in strict per-channel FIFO order across
/// reconnects, foreground resumes, channel-key grants, and channel switches
/// without depending on which channel is currently open on screen.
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
    bool observeLifecycle = true,
  }) : _storage = storage ?? chatOutboxStorage,
       _identity = identity ?? (() => ChatKeysController.instance.identity),
       _crypto = crypto ?? (() => ChatKeysController.instance.crypto),
       _host = host ?? (() => ChatKeysController.instance.identityHost),
       _userId = userId ?? (() => AppSettings.instance.userId.value),
       _sessionToken =
           sessionToken ?? (() => AppSettings.instance.sessionToken),
       _postMessage = postMessage ?? ChatMessagesService.postMessage,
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
    _engine = ChatOutboxEngine(
      sealPlaintext: _seal,
      openCiphertext: _open,
      postMessage:
          ({
            required channelId,
            required keyVersion,
            required ciphertext,
            required clientMessageId,
            rootId,
          }) => _postMessage(
            channelId,
            keyVersion,
            ciphertext,
            clientMessageId: clientMessageId,
            rootId: rootId,
          ),
      ensureKeys: _ensureChannelKeys,
      currentKeyVersion: _currentVersion,
      classifyError: classifySendError,
      loadEntries: _loadPersistedEntries,
      saveEntries: _savePersistedEntries,
      buildFollowUpPlaintext: _buildFollowUpPlaintext,
      extractDraftText: _extractDraftText,
      isChannelWaiting: _isChannelWaiting,
      hasKeyMismatch: _hasKeyMismatch,
      isOnline: () => _connectionMode() != ConnectionMode.offline,
      isUnlocked: () => _isOpenForCurrentScope,
      now: _now,
      schedule: _schedule,
      newClientMessageId: _newClientMessageId,
      onStored: _handleStored,
      onChanged: notifyListeners,
      maxEntries: _storage.isWeb
          ? ChatConfig.outboxMaxEntriesWeb
          : ChatConfig.outboxMaxEntriesNative,
      maxBytes: _storage.isWeb ? 0 : ChatConfig.outboxMaxBytesNative,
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
      );
    } finally {
      plaintext.fillRange(0, plaintext.length, 0);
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

  /// Discards queued or failed entry [clientMessageId] without sending it.
  Future<bool> discard(String clientMessageId) =>
      _engine.discard(clientMessageId);

  /// Decrypts [clientMessageId]'s text for returning to the composer draft
  /// (null for stickers) and deletes the entry from the outbox.
  Future<String?> copyToDraft(String clientMessageId) =>
      _engine.takeForDraft(clientMessageId);

  /// Removes every outbox entry belonging to [channelId] (for example when the
  /// user leaves or deletes a channel).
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
  }) {
    final preview = previewFor(entry);
    final text = preview?.text ?? '';
    final canCopyToDraft = preview != null && !preview.isSticker;
    final age = _now().difference(entry.writtenAt);
    final writtenLabel = age > const Duration(minutes: 1)
        ? 'Written ${_formatLocalClock(entry.writtenAt.toLocal())}'
        : null;

    if (entry.state == ChatOutboxState.sending) {
      return ChatOutboxItem(
        id: entry.clientMessageId,
        text: text,
        state: ChatOutboxItemState.sending,
        statusLabel: Errors.chatOutboxSending,
        canCopyToDraft: false,
      );
    }
    if (entry.state == ChatOutboxState.failed) {
      return ChatOutboxItem(
        id: entry.clientMessageId,
        text: text,
        state: ChatOutboxItemState.failed,
        error: Errors.chatOutboxFailure(
          entry.failureKind ?? ChatOutboxFailureKind.permanent,
        ),
        writtenLabel: writtenLabel,
        canCopyToDraft: canCopyToDraft,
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
      );
    }
    return ChatOutboxItem(
      id: entry.clientMessageId,
      text: text,
      state: ChatOutboxItemState.queued,
      statusLabel: Errors.chatOutboxWaiting,
      writtenLabel: writtenLabel,
      canCopyToDraft: canCopyToDraft,
    );
  }

  /// Classifies a send/ensureKeys error into transient-hold vs permanent-fail.
  static ChatOutboxErrorClassification classifySendError(
    Object error,
    ChatOutboxEntry entry,
  ) {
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
      return const ChatOutboxErrorClassification(
        ChatOutboxErrorClass.permanent,
        failureKind: ChatOutboxFailureKind.tooLong,
      );
    }
    if (statusCode == 403) {
      return const ChatOutboxErrorClassification(
        ChatOutboxErrorClass.permanent,
        failureKind: ChatOutboxFailureKind.noPermission,
      );
    }
    if (statusCode == 404) {
      final isChannelGone =
          entry.rootId == null ||
          (serverMessage?.toLowerCase().contains('channel') ?? false);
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
    if (stored is ChatMessage && !_storedController.isClosed) {
      _storedController.add(stored);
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

  static String _formatLocalClock(DateTime local) {
    final hour12 = local.hour % 12 == 0 ? 12 : local.hour % 12;
    final minute = local.minute.toString().padLeft(2, '0');
    final period = local.hour >= 12 ? 'PM' : 'AM';
    return '$hour12:$minute $period';
  }
}
