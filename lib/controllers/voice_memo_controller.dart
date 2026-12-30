import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/voice_memo_recorder.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/voice_memo_name.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Uploads files into a folder, keeping both on a name clash —
/// [FilesService.uploadFilesFromFormData].
typedef UploadVoiceMemoFn =
    Future<List<String>> Function(
      String folder,
      List<http.MultipartFile> files, {
      bool keepBoth,
    });

/// Records one voice memo from the microphone and saves it into [folder]
/// (#4930), for Files' Record action.
///
/// [start] asks for the microphone and starts recording; a refusal leaves
/// [status] at [VoiceMemoRecorderStatus.blocked] with copy saying how to
/// allow it, and calling [start] again is the way forward. So does being in a
/// voice room, which has the microphone to itself (#5943). [stop] uploads the
/// memo, named with the date and time, through the ordinary upload endpoint,
/// which publishes it on the event bus as any upload does. [discard], or
/// disposing mid-recording, throws the recording away.
class VoiceMemoController extends ChangeNotifier {
  /// Creates a controller recording into [folder] with the real services
  /// unless overridden.
  VoiceMemoController({
    required this.folder,
    VoiceMemoRecorder? recorder,
    UploadVoiceMemoFn upload = FilesService.uploadFilesFromFormData,
    String? extension,
    bool web = kIsWeb,
    bool Function()? isInRoom,
    DateTime Function() now = DateTime.now,
    Duration tick = const Duration(milliseconds: 250),
  }) : _recorder = recorder ?? VoiceMemoRecorder(),
       _upload = upload,
       _extension = extension ?? VoiceMemoRecorder.extension,
       _web = web,
       _isInRoom = isInRoom ?? (() => ChatRoomController.instance.isIn),
       _now = now,
       _tick = tick;

  /// The folder the memo is saved into, as Files names it.
  final String folder;

  final VoiceMemoRecorder _recorder;
  final UploadVoiceMemoFn _upload;
  final String _extension;
  final bool _web;
  final bool Function() _isInRoom;
  final DateTime Function() _now;
  final Duration _tick;

  VoiceMemoRecorderStatus _status = VoiceMemoRecorderStatus.starting;
  Duration _elapsed = Duration.zero;
  String? _message;
  DateTime? _startedAt;
  Timer? _timer;
  bool _disposed = false;

  /// Where the recording is.
  VoiceMemoRecorderStatus get status => _status;

  /// How long the memo has been recording.
  Duration get elapsed => _elapsed;

  /// Why recording stopped short, while [status] is blocked.
  String? get message => _message;

  /// Asks for the microphone and starts recording. Also the retry after a
  /// refusal or a failure.
  Future<void> start() async {
    if (_status == VoiceMemoRecorderStatus.recording ||
        _status == VoiceMemoRecorderStatus.saving) {
      return;
    }
    if (_isInRoom()) {
      _set(
        VoiceMemoRecorderStatus.blocked,
        message: Errors.voiceRoomHasMicrophone,
      );
      return;
    }
    _set(VoiceMemoRecorderStatus.starting);
    try {
      if (!await _recorder.hasPermission()) {
        _set(
          VoiceMemoRecorderStatus.blocked,
          message: Errors.microphoneDenied(web: _web),
        );
        return;
      }
      if (_disposed) return;
      await _recorder.start();
    } catch (e) {
      _set(
        VoiceMemoRecorderStatus.blocked,
        message: Errors.message(e, 'start recording'),
      );
      return;
    }
    if (_disposed) {
      unawaited(_recorder.cancel());
      return;
    }
    _startedAt = _now();
    _elapsed = Duration.zero;
    _timer = Timer.periodic(_tick, (_) {
      _elapsed = _now().difference(_startedAt!);
      _notify();
    });
    _set(VoiceMemoRecorderStatus.recording);
  }

  /// Stops recording and saves the memo into [folder]. Returns where it
  /// landed (its name, from a Quark too old to say), or null when it was not
  /// saved, with [message] saying why.
  Future<String?> stop() async {
    if (_status != VoiceMemoRecorderStatus.recording) return null;
    _stopTimer();
    final name = voiceMemoName(_startedAt ?? _now(), _extension);
    _set(VoiceMemoRecorderStatus.saving);
    VoiceMemoTake? take;
    try {
      take = await _recorder.stop(name);
      if (take == null) {
        _set(VoiceMemoRecorderStatus.blocked, message: Errors.voiceMemoEmpty);
        return null;
      }
      // It stays saving: the caller closes the recorder on success.
      final landed = await _upload(folder, [take.file], keepBoth: true);
      return landed.isEmpty ? name : landed.first;
    } catch (e) {
      _set(
        VoiceMemoRecorderStatus.blocked,
        message: Errors.upload(e, 'save the voice memo'),
      );
      return null;
    } finally {
      await take?.release();
    }
  }

  /// Stops recording and throws the recording away.
  Future<void> discard() async {
    _stopTimer();
    if (_status == VoiceMemoRecorderStatus.recording) {
      _set(VoiceMemoRecorderStatus.starting);
      await _recorder.cancel();
    }
  }

  void _set(VoiceMemoRecorderStatus status, {String? message}) {
    _status = status;
    _message = message;
    _notify();
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _stopTimer();
    // The sheet closing mid-recording discards it; dispose frees the
    // microphone either way.
    final recording = _status == VoiceMemoRecorderStatus.recording;
    unawaited(() async {
      try {
        if (recording) await _recorder.cancel();
        await _recorder.dispose();
      } catch (e) {
        debugPrint('[voice_memo_controller] releasing the recorder: $e');
      }
    }());
    super.dispose();
  }
}
