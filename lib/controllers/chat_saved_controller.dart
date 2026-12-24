import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/chat_channel_keys_controller.dart';
import 'package:quark/controllers/chat_channel_previews_controller.dart';
import 'package:quark/controllers/chat_keys_controller.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/services/chat_messages_service.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// This account's saved chat messages (#3562), most recently saved first,
/// each opened on the device into one line as the channel list's previews
/// are.
///
/// The list is the account's alone: the Quark keeps which messages were
/// saved, never their text, and serves them only to this account. A
/// message's ciphertext is opened here under the key this account holds for
/// its channel, and only the line is kept, in memory.
///
/// - [load] reads the first page, or with `more` the page after it.
/// - [remove] takes a message off the list at once and goes back if the
///   Quark refuses.
/// - `chat_saved_changed`, heard only by this account's sessions, drops a
///   message taken off elsewhere and reads the first page again for one
///   saved elsewhere. `chat_message_deleted` drops a message deleted for
///   everyone, and `chat_message_edited` opens the new text.
/// - A message whose key has not arrived has no line; its channel's keys
///   are brought up to date once, and the line opens when the key lands.
///   Locking chat drops every line.
class ChatSavedController extends ChangeNotifier with SafeNotifier {
  /// Builds a controller. Every collaborator has a real default; tests pass
  /// fakes. [openMessage] is a message's plaintext, or null when it won't
  /// open.
  ChatSavedController({
    Future<({List<ChatSavedMessage> saved, int? nextBefore})> Function({
      int? before,
    })?
    fetchSaved,
    Future<void> Function(int messageId, {required bool saved})? setSaved,
    Future<bool> Function(int channelId)? ensureKeys,
    Uint8List? Function(ChatMessage message)? openMessage,
    bool Function()? isUnlocked,
    Listenable? keyChanges,
    Stream<FileEvent>? events,
  }) : _fetchSaved = fetchSaved ?? ChatMessagesService.fetchSaved,
       _setSaved = setSaved ?? ChatMessagesService.setSaved,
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

  final Future<({List<ChatSavedMessage> saved, int? nextBefore})> Function({
    int? before,
  })
  _fetchSaved;
  final Future<void> Function(int messageId, {required bool saved}) _setSaved;
  final Future<bool> Function(int channelId) _ensureKeys;
  final Uint8List? Function(ChatMessage message) _openMessage;
  final bool Function() _isUnlocked;
  final Listenable _keyChanges;
  late final StreamSubscription<FileEvent> _events;

  List<ChatSavedMessage> _saved = const [];

  /// Each saved message's line, by message id, for those that opened.
  final Map<int, String> _lines = {};

  /// Channels whose keys were brought up to date since chat last unlocked.
  final Set<int> _keysAsked = {};

  /// The `before` of the next page, null once the last page is in.
  int? _before;

  /// Whether a page has been read, so an event elsewhere reads it again.
  bool _read = false;

  /// The saved messages, most recently saved first.
  List<ChatSavedMessage> get saved => _saved;

  /// Whether a page is loading.
  bool isLoading = false;

  /// Why the last [load] failed, for `Errors.message`; null when it worked.
  Object? error;

  /// Whether there is a page after [saved].
  bool get hasMore => _before != null;

  /// Message [messageId]'s line, or null while it can't be shown.
  String? lineOf(int messageId) => _lines[messageId];

  /// The saved messages for `QuarkSavedMessageList`, each channel named by
  /// [channelName] and its line as [shown] gives it.
  List<ChatSavedItem> items(
    String Function(int channelId) channelName, {
    String Function(int channelId, String line)? shown,
  }) => [
    for (final s in _saved)
      ChatSavedItem(
        messageId: '${s.message.id}',
        channelId: '${s.message.channelId}',
        channelName: channelName(s.message.channelId),
        sentAt: s.message.createdAt.toLocal(),
        line: switch (_lines[s.message.id]) {
          null => null,
          final line => shown?.call(s.message.channelId, line) ?? line,
        },
      ),
  ];

  /// The saved message with id [messageId], or null when it isn't listed.
  ChatSavedMessage? find(int messageId) =>
      _saved.where((s) => s.message.id == messageId).firstOrNull;

  /// Reads the first page, or with [more] the page after [saved]. Failures
  /// land in [error].
  Future<void> load({bool more = false}) async {
    if (isLoading || (more && !hasMore)) return;
    isLoading = true;
    notifyListeners();
    try {
      final page = await _fetchSaved(before: more ? _before : null);
      if (isDisposed) return;
      _saved = [if (more) ..._saved, ...page.saved];
      _before = page.nextBefore;
      _read = true;
      error = null;
      for (final s in page.saved) {
        _openLine(s.message);
      }
    } catch (e) {
      error = e;
    } finally {
      isLoading = false;
      notifyListeners();
    }
  }

  /// Takes message [messageId] off the list. It goes at once and comes back
  /// if the Quark refuses; the failure is rethrown.
  Future<void> remove(int messageId) async {
    final at = _saved.indexWhere((s) => s.message.id == messageId);
    if (at < 0) return;
    final removed = _saved[at];
    _saved = [..._saved]..removeAt(at);
    notifyListeners();
    try {
      await _setSaved(messageId, saved: false);
    } catch (_) {
      if (!isDisposed && find(messageId) == null) {
        _saved = [..._saved]..insert(at.clamp(0, _saved.length), removed);
        notifyListeners();
      }
      rethrow;
    }
  }

  @override
  void dispose() {
    _events.cancel();
    _keyChanges.removeListener(_onKeysChanged);
    _lines.clear();
    super.dispose();
  }

  /// Opens [message]'s line, and brings its channel's keys up to date once
  /// when the key is missing.
  void _openLine(ChatMessage message) {
    final plain = _isUnlocked() ? _openMessage(message) : null;
    final line = plain == null
        ? null
        : ChatChannelPreviewsController.lineOf(plain, message);
    if (line == null) {
      _lines.remove(message.id);
    } else {
      _lines[message.id] = line;
    }
    if (plain != null || !_isUnlocked()) return;
    if (!_keysAsked.add(message.channelId)) return;
    _ensureKeys(message.channelId).catchError((Object e) {
      debugPrint(
        '[chat_saved_controller.dart] keys for ${message.channelId}: $e',
      );
      return false;
    });
  }

  /// Reopens every line when a key lands or chat unlocks, and drops them
  /// all when it locks.
  void _onKeysChanged() {
    if (!_isUnlocked()) _keysAsked.clear();
    final before = Map.of(_lines);
    for (final s in _saved) {
      _openLine(s.message);
    }
    if (!mapEquals(before, _lines)) notifyListeners();
  }

  void _onEvent(FileEvent event) {
    final data = event.data;
    if (data is! Map) return;
    switch (event.kind) {
      case 'chat_saved_changed':
        final id = (data['messageId'] as num?)?.toInt();
        if (id == null || !_read) return;
        if (data['saved'] == true) {
          if (find(id) == null) unawaited(load());
        } else {
          _drop(id);
        }
      case 'chat_message_deleted':
        _drop((data['messageId'] as num?)?.toInt());
      case 'chat_message_edited':
        final json = data['message'];
        if (json is! Map<String, dynamic>) return;
        final edited = ChatMessage.fromJson(json);
        final held = find(edited.id);
        if (held == null) return;
        _saved = [
          for (final s in _saved)
            s.message.id == edited.id
                ? ChatSavedMessage(
                    id: s.id,
                    savedAt: s.savedAt,
                    message: edited,
                  )
                : s,
        ];
        _openLine(edited);
        notifyListeners();
    }
  }

  /// Drops message [messageId] from the list, if it is there.
  void _drop(int? messageId) {
    if (messageId == null || find(messageId) == null) return;
    _saved = [
      for (final s in _saved)
        if (s.message.id != messageId) s,
    ];
    _lines.remove(messageId);
    notifyListeners();
  }
}
