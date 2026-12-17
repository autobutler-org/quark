import 'package:http/http.dart' as http;
import 'package:quark/services/voice_memo_recorder.dart';

/// A microphone that grants or refuses permission, and hands back a memo.
class FakeRecorder implements VoiceMemoRecorder {
  FakeRecorder({this.granted = true, this.startError, this.empty = false});

  bool granted;
  Object? startError;
  bool empty;
  final calls = <String>[];
  String? stoppedAs;
  int released = 0;

  @override
  Future<bool> hasPermission() async {
    calls.add('permission');
    return granted;
  }

  @override
  Future<void> start() async {
    calls.add('start');
    if (startError != null) throw startError!;
  }

  @override
  Future<VoiceMemoTake?> stop(String name) async {
    calls.add('stop');
    stoppedAs = name;
    if (empty) return null;
    return VoiceMemoTake(
      file: http.MultipartFile.fromBytes('files', [1, 2, 3], filename: name),
      release: () async => released++,
    );
  }

  @override
  Future<void> cancel() async => calls.add('cancel');

  @override
  Future<void> dispose() async => calls.add('dispose');
}
