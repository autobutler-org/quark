import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/chat_channel_keys_controller.dart';
import 'package:quark/controllers/chat_channel_previews_controller.dart';
import 'package:quark/controllers/chat_keys_controller.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/models/chat_poll.dart';
import 'package:quark/services/chat_attachment_message.dart';
import 'package:quark/services/chat_messages_service.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One channel's shared pinned chat messages (#5498), most recently pinned
/// first, capped at [maxPins] (25 by default), each decrypted on the device.
///
/// The Quark stores only which message is pinned, who pinned it, and when,
/// never plaintext. Each message's ciphertext is opened on the device under
/// the channel key version this member holds:
///
/// - [setChannel] scopes the controller to the active channel and loads its
///   pins when [loadNow] is true.
/// - [pin], [unpin], and [toggle] update the channel's shared pin list and
///   keep [pinnedIds] current for message menus and markers.
/// - If a late-joining member does not yet hold a pinned message's
///   `keyVersion`, [ensureKeys] is requested once and the item reports
///   `waitingForKey: true` until `keyChanges` fires, opening automatically as
///   soon as a member grants the key.
/// - `chat_pins_changed`, `chat_message_deleted`, and `chat_message_edited`
///   keep the pin list in sync live across devices.
class ChatPinsController extends ChangeNotifier with SafeNotifier {
  /// Builds a controller. Every collaborator defaults lazily or without
  /// touching platform channels so pure-Dart `test(...)` suites run without
  /// `WidgetsFlutterBinding`.
  ChatPinsController({
    Future<({List<ChatPinnedMessage> pins, int maxPins})> Function(
      int channelId,
    )?
    fetchPins,
    Future<ChatPinnedMessage> Function(int channelId, int messageId)?
    pinMessage,
    Future<void> Function(int channelId, int messageId)? unpinMessage,
    Future<bool> Function(int channelId)? ensureKeys,
    Uint8List? Function(ChatMessage message)? openMessage,
    bool Function()? isUnlocked,
    Listenable? keyChanges,
    Stream<FileEvent>? events,
  }) : _fetchPins = fetchPins ?? ChatMessagesService.fetchPins,
       _pinMessage = pinMessage ?? ChatMessagesService.pinMessage,
       _unpinMessage = unpinMessage ?? ChatMessagesService.unpinMessage,
       _ensureKeys =
           ensureKeys ?? ChatChannelKeysController.instance.ensureKeys,
       _openMessage = openMessage ?? ChatChannelPreviewsController.openPlain,
       _isUnlocked =
           isUnlocked ?? (() => ChatKeysController.instance.isUnlocked),
       _keyChanges =
           keyChanges ??
           Listenable.merge([
             ChatKeysController.instance,
             ChatChannelKeysController.instance,
           ]) {
    _keyChanges.addListener(_onKeysChanged);
    _events = (events ?? EventsService.instance.events).listen(_onEvent);
  }

  /// Default per-channel pin limit.
  static const int defaultMaxPins = 25;

  final Future<({List<ChatPinnedMessage> pins, int maxPins})> Function(
    int channelId,
  )
  _fetchPins;
  final Future<ChatPinnedMessage> Function(int channelId, int messageId)
  _pinMessage;
  final Future<void> Function(int channelId, int messageId) _unpinMessage;
  final Future<bool> Function(int channelId) _ensureKeys;
  final Uint8List? Function(ChatMessage message) _openMessage;
  final bool Function() _isUnlocked;
  final Listenable _keyChanges;
  late final StreamSubscription<FileEvent> _events;

  int? _channelId;
  int _generation = 0;
  List<ChatPinnedMessage> _pins = const [];
  int _maxPins = defaultMaxPins;
  bool _read = false;

  /// Decrypted preview line by message id for every pin whose key is held.
  final Map<int, String> _lines = {};

  ///Message ids currently waiting on a channel key version.
  final Set<int> _waitingIds = {};

  /// Channels whose keys were requested since chat last unlocked.
  final Set<int> _keysAsked = {};

  /// The active channel id, or null when no readable channel is open.
  int? get channelId => _channelId;

  /// The active channel's pinned messages, most recently pinned first.
  List<ChatPinnedMessage> get pins => _pins;

  /// Maximum live pins allowed in the active channel.
  int get maxPins => _maxPins;

  /// How many live pins the active channel currently holds.
  int get count => _pins.length;

  /// Whether the active channel has reached [maxPins].
  bool get isAtCapacity => _pins.length >= _maxPins && _maxPins > 0;

  /// The ids of the currently pinned messages in the active channel.
  Set<int> get pinnedIds => {for (final p in _pins) p.message.id};

  /// Whether message [messageId] is currently pinned in the active channel.
  bool isPinned(int messageId) => _pins.any((p) => p.message.id == messageId);

  /// Whether message [messageId] is waiting for a member to share the channel
  /// key version needed to decrypt it.
  bool isWaitingForKey(int messageId) => _waitingIds.contains(messageId);

  /// Whether the pin list is currently loading.
  bool isLoading = false;

  /// Why the last [load] failed, for `Errors.message`; null when it succeeded.
  Object? error;

  /// Decrypted preview line for message [messageId], or null while waiting for
  /// its key or when not pinned.
  String? lineOf(int messageId) => _lines[messageId];

  /// Finds pinned entry [messageId], or null when it is not pinned.
  ChatPinnedMessage? find(int messageId) =>
      _pins.where((p) => p.message.id == messageId).firstOrNull;

  /// Switches the active channel to [channelId] and loads its pins when
  /// [loadNow] is true.
  void setChannel(int? channelId, {bool loadNow = true}) {
    if (_channelId == channelId) {
      if (channelId != null && loadNow && !_read && !isLoading) {
        unawaited(load());
      }
      return;
    }
    _generation++;
    _channelId = channelId;
    _pins = const [];
    _maxPins = defaultMaxPins;
    _lines.clear();
    _waitingIds.clear();
    _read = false;
    isLoading = false;
    error = null;
    notifyListeners();
    if (channelId != null && loadNow) {
      unawaited(load());
    }
  }

  /// Fetches the active channel's pinned messages. Failures land in [error].
  Future<void> load() async {
    final target = _channelId;
    if (target == null) return;
    final gen = ++_generation;
    isLoading = true;
    notifyListeners();
    try {
      final result = await _fetchPins(target);
      if (isDisposed || gen != _generation || _channelId != target) return;
      _pins = List.unmodifiable(result.pins);
      _maxPins = result.maxPins;
      _read = true;
      error = null;
      _lines.clear();
      _waitingIds.clear();
      for (final p in _pins) {
        _openLine(p.message);
      }
    } catch (e) {
      if (isDisposed || gen != _generation || _channelId != target) return;
      error = e;
    } finally {
      if (!isDisposed && gen == _generation && _channelId == target) {
        isLoading = false;
        notifyListeners();
      }
    }
  }

  /// Pins message [messageId] in the active channel. Rethrows refusals (such
  /// as 409 when at 25 pins) for the caller to route through `Errors.chatPin`.
  Future<void> pin(int messageId) async {
    final target = _channelId;
    if (target == null) return;
    final pinned = await _pinMessage(target, messageId);
    if (isDisposed || _channelId != target) return;
    _pins = [
      pinned,
      for (final existing in _pins)
        if (existing.message.id != messageId) existing,
    ];
    _openLine(pinned.message);
    notifyListeners();
  }

  /// Unpins message [messageId] from the active channel. Optimistically drops
  /// the row immediately and restores it if the Quark refuses.
  Future<void> unpin(int messageId) async {
    final target = _channelId;
    if (target == null) return;
    final at = _pins.indexWhere((p) => p.message.id == messageId);
    final removed = at >= 0 ? _pins[at] : null;
    if (at >= 0) {
      _pins = [..._pins]..removeAt(at);
      notifyListeners();
    }
    try {
      await _unpinMessage(target, messageId);
      if (!isDisposed && _channelId == target) {
        _lines.remove(messageId);
        _waitingIds.remove(messageId);
      }
    } catch (_) {
      if (!isDisposed &&
          _channelId == target &&
          removed != null &&
          find(messageId) == null) {
        _pins = [..._pins]..insert(at.clamp(0, _pins.length), removed);
        _openLine(removed.message);
        notifyListeners();
      }
      rethrow;
    }
  }

  /// Toggles whether message [messageId] is pinned in the active channel;
  /// returns true when the action was pinning and false when unpinning.
  Future<bool> toggle(int messageId) async {
    if (isPinned(messageId)) {
      await unpin(messageId);
      return false;
    }
    await pin(messageId);
    return true;
  }

  /// Builds view items for `QuarkPinnedMessageList`.
  List<ChatPinnedItem> items({
    required String Function(int userId) authorName,
    String Function(int userId, String fallbackName)? pinnerName,
    String Function(String line)? shownLine,
  }) => [
    for (final p in _pins)
      ChatPinnedItem(
        messageId: '${p.message.id}',
        authorName: authorName(p.message.authorId),
        sentAt: p.message.createdAt.toLocal(),
        pinnedAt: p.pinnedAt.toLocal(),
        pinnedByName: p.pinnedBy == 0
            ? (p.pinnedByName.isEmpty ? null : p.pinnedByName)
            : (pinnerName?.call(p.pinnedBy, p.pinnedByName) ??
                  (p.pinnedByName.isNotEmpty
                      ? p.pinnedByName
                      : authorName(p.pinnedBy))),
        waitingForKey: _waitingIds.contains(p.message.id),
        line: switch (_lines[p.message.id]) {
          null => null,
          final line => shownLine?.call(line) ?? line,
        },
      ),
  ];

  @override
  void dispose() {
    _events.cancel();
    _keyChanges.removeListener(_onKeysChanged);
    _lines.clear();
    _waitingIds.clear();
    super.dispose();
  }

  void _openLine(ChatMessage message) {
    final unlocked = _isUnlocked();
    final plain = unlocked ? _openMessage(message) : null;
    if (plain == null) {
      _lines.remove(message.id);
      _waitingIds.add(message.id);
      if (!unlocked || !_keysAsked.add(message.channelId)) return;
      _ensureKeys(message.channelId).catchError((Object e) {
        debugPrint(
          '[chat_pins_controller.dart] keys for ${message.channelId}: $e',
        );
        return false;
      });
      return;
    }
    _waitingIds.remove(message.id);
    final line = _formatLine(plain, message);
    if (line == null) {
      _lines.remove(message.id);
    } else {
      _lines[message.id] = line;
    }
  }

  static String? _formatLine(Uint8List plain, ChatMessage message) {
    try {
      final decoded = decodeAttachmentMessage(plain);
      final text = decoded?.text ?? utf8.decode(plain);
      final poll = ChatPollQuestion.parse(text);
      if (poll != null) {
        return ChatChannelPreviewsController.lineOf(
          plain,
          message.poll != null
              ? message
              : message.copyWith(
                  poll: const ChatPoll(
                    allowChange: false,
                    anonymous: false,
                    resultsAfterClose: false,
                    closed: false,
                  ),
                ),
        );
      }
    } on FormatException {
      return null;
    }
    return ChatChannelPreviewsController.lineOf(plain, message);
  }

  void _onKeysChanged() {
    if (!_isUnlocked()) _keysAsked.clear();
    final beforeLines = Map.of(_lines);
    final beforeWaiting = Set.of(_waitingIds);
    for (final p in _pins) {
      _openLine(p.message);
    }
    if (!mapEquals(beforeLines, _lines) ||
        !setEquals(beforeWaiting, _waitingIds)) {
      notifyListeners();
    }
  }

  void _onEvent(FileEvent event) {
    final data = event.data;
    if (data is! Map || _channelId == null) return;
    switch (event.kind) {
      case 'chat_pins_changed':
        final eventChannel = (data['channelId'] as num?)?.toInt();
        if (eventChannel != _channelId) return;
        final id = (data['messageId'] as num?)?.toInt();
        if (data['pinned'] == false && id != null) {
          _drop(id);
        } else if (_read || !isLoading) {
          if (id == null || find(id) == null) unawaited(load());
        }
      case 'chat_message_deleted':
        _drop((data['messageId'] as num?)?.toInt());
      case 'chat_message_edited':
        final json = data['message'];
        if (json is! Map<String, dynamic>) return;
        final edited = ChatMessage.fromJson(json);
        if (edited.channelId != _channelId || find(edited.id) == null) return;
        _pins = [
          for (final p in _pins)
            p.message.id == edited.id
                ? ChatPinnedMessage(
                    pinnedAt: p.pinnedAt,
                    pinnedBy: p.pinnedBy,
                    pinnedByName: p.pinnedByName,
                    message: edited,
                  )
                : p,
        ];
        _openLine(edited);
        notifyListeners();
    }
  }

  void _drop(int? messageId) {
    if (messageId == null || find(messageId) == null) return;
    _pins = [
      for (final p in _pins)
        if (p.message.id != messageId) p,
    ];
    _lines.remove(messageId);
    _waitingIds.remove(messageId);
    notifyListeners();
  }
}
