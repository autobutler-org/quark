import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/services/chat_attachment_save.dart';
import 'package:quark/services/chat_save_canceled.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark/utils/voice_memo_name.dart';
import 'package:quark/utils/voice_message_joiner.dart';

/// One voice message in a thread: the message it is in, when that was sent,
/// and the file.
typedef ChatVoiceEntry = ({
  int messageId,
  DateTime sentAt,
  ChatOpenAttachment file,
});

/// What a timeline holds: its voice messages, oldest first, and the id of the
/// oldest message of any kind, null when it holds none.
typedef HeldVoiceMessages = ({int? oldestId, List<ChatVoiceEntry> messages});

/// How many of the voice messages in a range went into the file.
typedef SavedVoiceRange = ({int saved, int total});

/// Picks a range of an open channel's voice messages and saves them as one
/// audio file (#5839).
///
/// [start] begins at one message and runs to the latest, and [pick] ends the
/// range at another. [follow] keeps it current as messages arrive and go.
/// [saveToDevice] and [saveToFolder] join the messages with
/// [joinVoiceMessages] as they are downloaded, with [cancel] to stop. The
/// range stays picked until [close], so a save that was canceled or failed
/// can be tried again.
class ChatVoiceRangeController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller that saves for real unless overridden.
  ChatVoiceRangeController({
    Future<String?> Function({
          required Stream<List<int>> plaintext,
          required String fileName,
        })
        saveFile =
        saveChatAttachmentToDevice,
    Future<void> Function({
          required Stream<List<int>> plaintext,
          required String folder,
          required String fileName,
          bool Function()? isCanceled,
        })
        uploadFile =
        uploadChatAttachmentToFolder,
  }) : _saveFile = saveFile,
       _uploadFile = uploadFile;

  final Future<String?> Function({
    required Stream<List<int>> plaintext,
    required String fileName,
  })
  _saveFile;
  final Future<void> Function({
    required Stream<List<int>> plaintext,
    required String folder,
    required String fileName,
    bool Function()? isCanceled,
  })
  _uploadFile;

  /// The messages to pick from, oldest first.
  List<ChatVoiceEntry> _known = const [];
  int? _start;

  /// Where the range ends, or null for the latest.
  int? _end;

  /// Completes when the save running is canceled; null while none runs.
  Completer<void>? _cancel;
  double? _progress;
  bool _canCancel = true;

  /// Whether a range is being picked or saved.
  bool get isOpen => _start != null;

  /// Whether the range is being saved.
  bool get isSaving => _cancel != null;

  /// How much has been fetched, from 0 to 1, or null once all of it has and
  /// the file is being handed over.
  double? get progress => _progress;

  /// Whether [cancel] would stop the save. The device's own save dialog has a
  /// cancel of its own.
  bool get canCancel => _canCancel;

  /// The voice messages in the range, oldest first.
  List<ChatVoiceEntry> get range {
    final start = _start;
    if (start == null) return const [];
    final end = _end;
    final from = end == null ? start : math.min(start, end);
    final to = end == null ? null : math.max(start, end);
    return [
      for (final entry in _known)
        if (entry.messageId >= from && (to == null || entry.messageId <= to))
          entry,
    ];
  }

  /// How long the messages in the range are together, as they say.
  Duration get duration =>
      range.fold(Duration.zero, (sum, e) => sum + e.file.voice!.duration);

  /// Whether attachment [id] is in the range.
  bool contains(String id) => range.any((entry) => entry.file.id == id);

  /// Begins a range at message [messageId] of [held].
  void start(int messageId, HeldVoiceMessages held) {
    if (isSaving) return;
    _known = held.messages;
    _start = messageId;
    _end = null;
    notifyListeners();
  }

  /// Takes in what the timeline holds now. It lets go of its oldest messages
  /// when it catches up, and those stay in the range; one that is gone from
  /// among the rest was deleted.
  // ponytail: a gap of more than `ChatConfig.readCacheMessagesPerChannel` new
  // messages leaves the missed ones out of the range, and the count shows it.
  void follow(HeldVoiceMessages held) {
    final oldest = held.oldestId;
    if (!isOpen || oldest == null) return;
    final known = [
      for (final entry in _known)
        if (entry.messageId < oldest) entry,
      ...held.messages,
    ];
    final isSame = listEquals(
      [for (final entry in known) entry.file.id],
      [for (final entry in _known) entry.file.id],
    );
    if (isSame) return;
    _known = known;
    if (range.isEmpty && !isSaving) return close();
    notifyListeners();
  }

  /// Ends the range at attachment [id], before or after where it starts.
  void pick(String id) {
    final entry = _known.where((entry) => entry.file.id == id).firstOrNull;
    if (entry == null || !isOpen || isSaving) return;
    _end = entry.messageId;
    notifyListeners();
  }

  /// Stops the save running, and leaves the range picked. What it wrote is
  /// deleted.
  void cancel() {
    final cancel = _cancel;
    if (cancel == null || !_canCancel) return;
    _cancel = null;
    cancel.complete();
    notifyListeners();
  }

  /// Lets go of the range, and stops the save running.
  void close() {
    if (!isOpen) return;
    _cancel?.complete();
    _cancel = null;
    _start = null;
    _known = const [];
    notifyListeners();
  }

  /// Saves the range through the platform save, reading each file with
  /// [open]. Null when it was canceled here or in the save dialog. Failures
  /// are thrown.
  Future<SavedVoiceRange?> saveToDevice(
    Stream<List<int>> Function(ChatOpenAttachment file) open,
  ) => _save(
    open,
    isCancelable: false,
    hand: (plaintext, fileName, _) async =>
        await _saveFile(plaintext: plaintext, fileName: fileName) != null,
  );

  /// Uploads the range into [folder] of the reader's files, as
  /// [saveToDevice] saves it.
  Future<SavedVoiceRange?> saveToFolder(
    Stream<List<int>> Function(ChatOpenAttachment file) open,
    String folder,
  ) => _save(
    open,
    isCancelable: true,
    hand: (plaintext, fileName, isCanceled) async {
      await _uploadFile(
        plaintext: plaintext,
        folder: folder,
        fileName: fileName,
        isCanceled: isCanceled,
      );
      return true;
    },
  );

  /// Joins the range and gives it to [hand], which says whether it was kept.
  /// [isCancelable] is whether [hand] can be stopped once it has it all.
  Future<SavedVoiceRange?> _save(
    Stream<List<int>> Function(ChatOpenAttachment file) open, {
    required bool isCancelable,
    required Future<bool> Function(
      Stream<List<int>> plaintext,
      String fileName,
      bool Function() isCanceled,
    )
    hand,
  }) async {
    final picked = range;
    if (picked.isEmpty || isSaving) return null;
    final cancel = _cancel = Completer<void>();
    final firstAt = picked.first.sentAt.toLocal();
    final lastAt = picked.last.sentAt.toLocal();
    var joined = 0;

    Future<bool> join(List<ChatVoiceEntry> entries) async {
      joined = 0;
      _show(cancel, 0);
      final source = _joining(
        entries,
        open,
        cancel,
        onJoined: () => joined++,
        onDone: () => _show(cancel, null, canCancel: isCancelable),
      );
      final (head, stream) = await _peekFirst(_until(source, cancel.future));
      final isWav =
          head.length >= 4 &&
          head[0] == 0x52 &&
          head[1] == 0x49 &&
          head[2] == 0x46 &&
          head[3] == 0x46;
      return hand(
        stream,
        voiceMessagesName(firstAt, lastAt, isWav ? 'wav' : 'm4a'),
        () => cancel.isCompleted,
      );
    }

    try {
      bool isKept;
      try {
        isKept = await join(picked);
      } on VoiceClipsOutnumbered catch (e) {
        // Fetched again only when the first message is the odd one out.
        isKept = await join([for (final place in e.clips) picked[place]]);
      }
      if (!isKept || cancel.isCompleted) return null;
      return (saved: joined, total: picked.length);
    } catch (e) {
      if (!cancel.isCompleted) rethrow;
      if (e is! ChatSaveCanceled) {
        debugPrint('[chat_voice_range_controller.dart] after cancel: $e');
      }
      return null;
    } finally {
      if (identical(_cancel, cancel)) {
        _cancel = null;
        notifyListeners();
      }
    }
  }

  /// [entries] as one file, showing the progress of the save that [cancel]
  /// stops.
  Stream<List<int>> _joining(
    List<ChatVoiceEntry> entries,
    Stream<List<int>> Function(ChatOpenAttachment file) open,
    Completer<void> cancel, {
    required void Function() onJoined,
    required void Function() onDone,
  }) async* {
    final total = entries.fold(0, (sum, entry) => sum + entry.file.size);
    var place = 0;
    var before = 0;
    var read = 0;
    void show() {
      if (total > 0) _show(cancel, math.min((before + read) / total, 1));
    }

    yield* joinVoiceMessages(
      [
        for (final entry in entries)
          () => open(entry.file).map((chunk) {
            read += chunk.length;
            show();
            return chunk;
          }),
      ],
      onClip: (isJoined) {
        if (isJoined) onJoined();
        // All of it, though one that can't be joined isn't read to its end.
        before += entries[place++].file.size;
        read = 0;
        show();
      },
    );
    onDone();
  }

  /// Shows [progress] for the save that [cancel] stops, if it still runs.
  void _show(
    Completer<void> cancel,
    double? progress, {
    bool canCancel = true,
  }) {
    if (!identical(_cancel, cancel)) return;
    _progress = progress;
    _canCancel = canCancel;
    notifyListeners();
  }

  /// [source] until [canceled], when it fails with [ChatSaveCanceled] at
  /// once, even while waiting for the network.
  static Stream<List<int>> _until(
    Stream<List<int>> source,
    Future<void> canceled,
  ) {
    late final StreamSubscription<List<int>> from;
    late final StreamController<List<int>> to;
    to = StreamController(
      onListen: () {
        from = source.listen(to.add, onError: to.addError, onDone: to.close);
        unawaited(
          canceled.then((_) {
            if (to.isClosed) return;
            to.addError(const ChatSaveCanceled());
            unawaited(from.cancel());
            unawaited(to.close());
          }),
        );
      },
      onPause: () => from.pause(),
      onResume: () => from.resume(),
      // Not waited for: a stalled download ends when it next hears anything.
      onCancel: () => unawaited(from.cancel()),
    );
    return to.stream;
  }

  /// Waits for [source]'s first chunk and returns it alongside a stream that
  /// replays that chunk followed by the rest of [source].
  static Future<(List<int>, Stream<List<int>>)> _peekFirst(
    Stream<List<int>> source,
  ) {
    final first = Completer<(List<int>, Stream<List<int>>)>();
    late final StreamSubscription<List<int>> sub;
    StreamController<List<int>>? rest;

    sub = source.listen(
      (chunk) {
        if (rest == null) {
          sub.pause();
          late final StreamController<List<int>> controller;
          controller = StreamController<List<int>>(
            onListen: () {
              controller.add(chunk);
              sub.resume();
            },
            onPause: () => sub.pause(),
            onResume: () => sub.resume(),
            onCancel: () => unawaited(sub.cancel()),
          );
          rest = controller;
          first.complete((chunk, controller.stream));
          return;
        }
        rest!.add(chunk);
      },
      onError: (Object error, StackTrace stack) {
        if (rest == null) {
          if (!first.isCompleted) first.completeError(error, stack);
          return;
        }
        rest!.addError(error, stack);
      },
      onDone: () {
        if (rest == null) {
          if (!first.isCompleted) {
            first.complete((const <int>[], const Stream<List<int>>.empty()));
          }
          return;
        }
        unawaited(rest!.close());
      },
    );
    return first.future;
  }

  @override
  void dispose() {
    close();
    super.dispose();
  }
}
