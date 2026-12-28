import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:quark/controllers/chat_channel_keys_controller.dart';
import 'package:quark/controllers/chat_keys_controller.dart';
import 'package:quark/models/chat_channel.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/models/chat_poll.dart';
import 'package:quark/services/chat_attachment_message.dart';
import 'package:quark/services/chat_messages_service.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/chat_config.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Each chat channel's newest message as the channel list shows it (#4675):
/// a line of its text and when it was posted.
///
/// Chat is end-to-end encrypted, so the Quark only names each channel's
/// newest message, by id and time, in the channel list. This fetches that
/// one message and opens it on the device, under the key this account holds.
///
/// - [setChannels] takes the list the chat page loaded. A channel whose
///   newest message is not the one already held has it fetched, at most
///   [ChatConfig.channelPreviewFetches] at a time; one whose message is
///   unchanged costs nothing.
/// - `chat_message_created` carries the message, so a new one replaces the
///   preview with no request; `chat_message_edited` replaces the one held.
///   A side conversation's reply is never a channel's preview.
/// - `chat_message_deleted` of the message held reads back through the
///   channel's newest [ChatConfig.channelPreviewLookBack] messages for the
///   one before it.
/// - Only the ciphertext is kept, and the opened line cut to
///   [ChatConfig.channelPreviewLength] characters. While chat is locked no
///   line is open, and locking drops every one.
/// - A message whose key has not arrived has no line, only its time. The
///   channel's keys are brought up to date once per unlock, and the line
///   opens when the key lands.
class ChatChannelPreviewsController extends ChangeNotifier with SafeNotifier {
  /// Builds a controller. Every collaborator has a real default; tests pass
  /// fakes. [openMessage] is a message's plaintext, or null when it won't
  /// open.
  ChatChannelPreviewsController({
    Future<List<ChatMessage>> Function(int channelId, {int? before, int? limit})
        fetchMessages =
        ChatMessagesService.fetchMessages,
    Future<bool> Function(int channelId)? ensureKeys,
    Uint8List? Function(ChatMessage message)? openMessage,
    bool Function()? isUnlocked,
    Listenable? keyChanges,
    Stream<FileEvent>? events,
  }) : _fetchMessages = fetchMessages,
       _ensureKeys =
           ensureKeys ?? ChatChannelKeysController.instance.ensureKeys,
       _openMessage = openMessage ?? openPlain,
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

  final Future<List<ChatMessage>> Function(
    int channelId, {
    int? before,
    int? limit,
  })
  _fetchMessages;
  final Future<bool> Function(int channelId) _ensureKeys;
  final Uint8List? Function(ChatMessage message) _openMessage;
  final bool Function() _isUnlocked;
  final Listenable _keyChanges;
  late final StreamSubscription<FileEvent> _events;

  /// The channels this account reads, from the last list.
  Set<int> _readable = const {};

  /// Each channel's newest message as far as this device knows: its id and
  /// when it was posted.
  final Map<int, ({int id, DateTime at})> _newest = {};

  /// The newest message of each channel, once fetched or heard.
  final Map<int, ChatMessage> _messages = {};

  /// Each channel's line, for the messages that opened.
  final Map<int, String> _lines = {};

  /// Channels waiting for a fetch, and how many fetches are running.
  final Set<int> _queued = {};
  int _running = 0;

  /// Channels whose keys were brought up to date since chat last unlocked.
  final Set<int> _keysAsked = {};

  /// Channel [channelId]'s newest message on one line, or null when it has
  /// none, it has not been fetched, or it won't open.
  String? previewOf(int channelId) => _lines[channelId];

  /// When channel [channelId]'s newest message was posted, or null when it
  /// has none.
  DateTime? lastActivityOf(int channelId) => _newest[channelId]?.at;

  /// Takes the newest message of each channel in [channels], a list just
  /// loaded, and fetches the ones not held. A message heard since, newer
  /// than the one listed, is kept.
  void setChannels(List<ChatChannel> channels) {
    _readable = {
      for (final c in channels)
        if (c.canRead) c.id,
    };
    for (final c in channels) {
      final held = _newest[c.id];
      if (!c.canRead || c.lastMessageId == 0) {
        _forget(c.id);
      } else if (held == null || held.id < c.lastMessageId) {
        _newest[c.id] = (
          id: c.lastMessageId,
          at: c.lastMessageAt ?? held?.at ?? DateTime.now().toUtc(),
        );
      }
    }
    for (final id in _newest.keys.toList()) {
      if (!_readable.contains(id)) _forget(id);
    }
    for (final MapEntry(key: channelId, value: newest) in _newest.entries) {
      if (_messages[channelId]?.id != newest.id) _queue(channelId);
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _events.cancel();
    _keyChanges.removeListener(_onKeysChanged);
    super.dispose();
  }

  void _forget(int channelId) {
    _newest.remove(channelId);
    _messages.remove(channelId);
    _lines.remove(channelId);
  }

  void _queue(int channelId) {
    _queued.add(channelId);
    _pump();
  }

  /// Starts queued fetches up to [ChatConfig.channelPreviewFetches].
  void _pump() {
    while (_running < ChatConfig.channelPreviewFetches && _queued.isNotEmpty) {
      final next = _queued.first;
      _queued.remove(next);
      _running++;
      unawaited(
        _fetch(next).whenComplete(() {
          _running--;
          if (!isDisposed) _pump();
        }),
      );
    }
  }

  /// Fetches channel [channelId]'s newest message, the one [_newest] names.
  /// A failure leaves it without a line; the next list tries again.
  Future<void> _fetch(int channelId) async {
    final wanted = _newest[channelId];
    if (wanted == null || _messages[channelId]?.id == wanted.id) return;
    try {
      final page = await _fetchMessages(
        channelId,
        before: wanted.id + 1,
        limit: 1,
      );
      if (isDisposed || _newest[channelId]?.id != wanted.id) return;
      final message = page.where((m) => m.id == wanted.id).firstOrNull;
      if (message == null || message.isDeleted) return;
      _hold(message);
      notifyListeners();
    } catch (e) {
      debugPrint(
        '[chat_channel_previews_controller.dart] channel $channelId: $e',
      );
    }
  }

  /// Makes [message] its channel's newest and opens its line.
  void _hold(ChatMessage message) {
    final channelId = message.channelId;
    _newest[channelId] = (id: message.id, at: message.createdAt);
    _messages[channelId] = message;
    _openLine(channelId);
  }

  /// Opens channel [channelId]'s held message into [_lines], and brings its
  /// keys up to date once when the key is missing.
  void _openLine(int channelId) {
    final message = _messages[channelId];
    final plain = message == null || !_isUnlocked()
        ? null
        : _openMessage(message);
    final line = plain == null ? null : lineOf(plain, message!);
    if (line == null) {
      _lines.remove(channelId);
    } else {
      _lines[channelId] = line;
    }
    if (message == null || plain != null || !_isUnlocked()) return;
    if (!_keysAsked.add(channelId)) return;
    _ensureKeys(channelId).catchError((Object e) {
      debugPrint(
        '[chat_channel_previews_controller.dart] keys for $channelId: $e',
      );
      return false;
    });
  }

  /// Reopens every held message when a key lands or chat unlocks, and drops
  /// every line when it locks.
  void _onKeysChanged() {
    if (!_isUnlocked()) _keysAsked.clear();
    final before = Map.of(_lines);
    _messages.keys.forEach(_openLine);
    if (!mapEquals(before, _lines)) notifyListeners();
  }

  void _onEvent(FileEvent event) {
    final data = event.data;
    if (data is! Map) return;
    final channelId = (data['channelId'] as num?)?.toInt();
    if (channelId == null || !_readable.contains(channelId)) return;
    switch (event.kind) {
      case 'chat_message_created' || 'chat_message_edited':
        final json = data['message'];
        if (data['rootId'] != null || json is! Map<String, dynamic>) return;
        final ChatMessage message;
        try {
          message = ChatMessage.fromJson(json);
        } on Object catch (e) {
          // A row that doesn't read leaves the preview for the next list.
          debugPrint('[chat_channel_previews_controller.dart] event: $e');
          return;
        }
        if (message.rootId != null || message.isDeleted) return;
        final held = _newest[channelId]?.id ?? 0;
        final isNew = event.kind == 'chat_message_created'
            ? message.id > held
            : message.id == held;
        if (!isNew) return;
        _hold(message);
        notifyListeners();
      case 'chat_message_deleted':
        final id = (data['messageId'] as num?)?.toInt();
        if (id == null || id != _newest[channelId]?.id) return;
        unawaited(_replaceDeleted(channelId, id));
    }
  }

  /// Finds the message before deleted [deletedId] in channel [channelId],
  /// among its newest [ChatConfig.channelPreviewLookBack]; with none there,
  /// the channel shows nothing until the next list names one.
  Future<void> _replaceDeleted(int channelId, int deletedId) async {
    try {
      final page = await _fetchMessages(
        channelId,
        limit: ChatConfig.channelPreviewLookBack,
      );
      if (isDisposed || _newest[channelId]?.id != deletedId) return;
      final previous = page.reversed
          .where((m) => !m.isDeleted && m.rootId == null && m.id != deletedId)
          .firstOrNull;
      if (previous == null) {
        _forget(channelId);
      } else {
        _hold(previous);
      }
      notifyListeners();
    } catch (e) {
      debugPrint(
        '[chat_channel_previews_controller.dart] channel $channelId: $e',
      );
    }
  }

  /// The line for [message], whose plaintext is [plain]: a poll's question,
  /// otherwise its text without Markdown on one line, otherwise its files'
  /// names, a voice message's being "Voice message" (#5837). Null when there is
  /// nothing to show. The saved list (#3562) shows its messages the same way.
  static String? lineOf(Uint8List plain, ChatMessage message) {
    final DecodedAttachmentMessage? decoded;
    final String text;
    try {
      decoded = decodeAttachmentMessage(plain);
      text = decoded?.text ?? utf8.decode(plain);
    } on FormatException {
      return null;
    }
    final question = message.poll == null ? null : ChatPollQuestion.parse(text);
    if (question != null) {
      final kind = question.plan == null ? 'Poll' : 'Event';
      return _cut('$kind: ${question.prompt}');
    }
    final line = ChatMarkdown.oneLine(text);
    if (line.isNotEmpty) return _cut(line);
    final files = decoded?.attachments ?? const [];
    return switch (files.length) {
      0 => null,
      1 => _cut(files.first.label),
      final n => _cut('${files.first.label} and ${n - 1} more'),
    };
  }

  /// [line] cut to [ChatConfig.channelPreviewLength] characters, whole.
  static String _cut(String line) =>
      line.characters.take(ChatConfig.channelPreviewLength).toString();

  /// [message]'s plaintext under the key this account holds for it, or null
  /// when chat is locked, the key has not arrived, or it won't open. Any
  /// channel's message opens here, which the saved list (#3562) needs too.
  static Uint8List? openPlain(ChatMessage message) {
    final ciphertext = message.ciphertext;
    final crypto = ChatKeysController.instance.crypto;
    final key = ChatChannelKeysController.instance.keyFor(
      message.channelId,
      message.keyVersion,
    );
    if (ciphertext == null || crypto == null || key == null) return null;
    try {
      return crypto.decrypt(
        ciphertext,
        key,
        additionalData: crypto.messageAad(
          channelId: message.channelId,
          keyVersion: message.keyVersion,
          rootId: message.rootId,
        ),
      );
    } on Object {
      return null;
    }
  }
}
