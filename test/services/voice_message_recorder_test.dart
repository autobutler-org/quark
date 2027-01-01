import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/voice_memo_recorder.dart';
import 'package:quark/services/voice_memo_recorder_io.dart';
import 'package:quark/services/voice_message_recorder.dart';
import 'package:record/record.dart';

/// The `record` plugin, writing a small file where it is told to.
class _FakeAudioRecorder extends Fake implements AudioRecorder {
  _FakeAudioRecorder({required this.aac});

  /// Whether AAC can be recorded here.
  final bool aac;
  RecordConfig? config;
  String? path;
  bool returnsPath = true;
  final states = StreamController<RecordState>.broadcast();
  final stops = StreamController<RecordStop>.broadcast();
  final amplitudes = StreamController<Amplitude>();

  @override
  Future<bool> isEncoderSupported(AudioEncoder encoder) async =>
      encoder != AudioEncoder.aacLc || aac;

  @override
  Stream<RecordState> onStateChanged() => states.stream;

  @override
  Stream<RecordStop> onStopped() => stops.stream;

  @override
  Stream<Amplitude> onAmplitudeChanged(Duration interval) => amplitudes.stream;

  @override
  Future<void> start(RecordConfig config, {required String path}) async {
    this.config = config;
    this.path = path;
    File(path).writeAsBytesSync([1, 2, 3]);
  }

  @override
  Future<String?> stop() async => returnsPath ? path : null;

  @override
  Future<void> dispose() async {}
}

/// Chat asks for the one format every voice message shares, and for WAV
/// where it can't be recorded (#5837).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    final dir = Directory.systemTemp.createTempSync('voice_message_test');
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          ..setMockMethodCallHandler(paths, (_) async => dir.path);
    addTearDown(() {
      messenger.setMockMethodCallHandler(paths, null);
      dir.deleteSync(recursive: true);
    });
  });

  test('asks for mono AAC at 64 kbit/s and 48 kHz', () async {
    final plugin = _FakeAudioRecorder(aac: true);
    final recorder = VoiceMessageRecorder(recorder: plugin);
    await recorder.start();

    final config = plugin.config!;
    expect(config.encoder, AudioEncoder.aacLc);
    expect(config.numChannels, 1);
    expect(config.bitRate, 64000);
    expect(config.sampleRate, 48000);
    expect(plugin.path, endsWith('.m4a'));

    final take = (await recorder.stop())!;
    expect(take.bytes, [1, 2, 3]);
    expect((take.mime, take.extension), ('audio/mp4', 'm4a'));
    expect(File(plugin.path!).existsSync(), isFalse);
    await recorder.dispose();
  });

  test('records 16 kHz mono WAV where AAC is not supported', () async {
    final plugin = _FakeAudioRecorder(aac: false);
    final recorder = VoiceMessageRecorder(recorder: plugin);
    await recorder.start();

    final config = plugin.config!;
    expect(config.encoder, AudioEncoder.wav);
    expect(config.numChannels, 1);
    expect(config.sampleRate, 16000);
    final take = (await recorder.stop())!;
    expect((take.mime, take.extension), ('audio/wav', 'wav'));
    await recorder.dispose();
  });

  test('a phone call is an interruption, and the recording is kept', () async {
    final plugin = _FakeAudioRecorder(aac: true);
    final recorder = VoiceMessageRecorder(recorder: plugin);
    var interruptions = 0;
    recorder.interrupted.listen((_) => interruptions++);
    await recorder.start();
    plugin.states.add(RecordState.record);
    await pumpEventQueue();
    expect(interruptions, 0);

    plugin.states.add(RecordState.pause);
    await pumpEventQueue();
    expect(interruptions, 1);
    expect((await recorder.stop())!.bytes, [1, 2, 3]);
    await recorder.dispose();
  });

  test('a recording the platform ended itself is read from where it says it '
      'is', () async {
    final plugin = _FakeAudioRecorder(aac: true)..returnsPath = false;
    final recorder = VoiceMessageRecorder(recorder: plugin);
    await recorder.start();
    plugin.stops.add(
      RecordStop(reason: RecordStopReason.values.first, path: plugin.path),
    );
    await pumpEventQueue();

    expect((await recorder.stop())!.bytes, [1, 2, 3]);
    await recorder.dispose();
  });

  test('levels run from silence at 0 to full scale at 1', () async {
    final plugin = _FakeAudioRecorder(aac: true);
    final recorder = VoiceMessageRecorder(recorder: plugin);
    for (final db in [-160.0, -50.0, -25.0, 0.0]) {
      plugin.amplitudes.add(Amplitude(current: db, max: 0));
    }
    expect(await recorder.levels.take(4).toList(), [0, 0, 0.5, 1]);
    await recorder.dispose();
  });

  test(
    'hasLinuxVoiceTools checks for executable parecord and ffmpeg (#6038)',
    () {
      final bin = Directory.systemTemp.createTempSync('voice_tools_test');
      addTearDown(() => bin.deleteSync(recursive: true));

      expect(hasLinuxVoiceTools(path: ''), isFalse);
      expect(hasLinuxVoiceTools(path: bin.path), isFalse);

      final parecord = File('${bin.path}/parecord')
        ..writeAsStringSync('#!/bin/sh\n');
      final ffmpeg = File('${bin.path}/ffmpeg')
        ..writeAsStringSync('#!/bin/sh\n');
      if (!Platform.isWindows) {
        // Not executable yet.
        expect(hasLinuxVoiceTools(path: bin.path), isFalse);
        Process.runSync('chmod', ['+x', parecord.path]);
        expect(hasLinuxVoiceTools(path: bin.path), isFalse);
        Process.runSync('chmod', ['+x', ffmpeg.path]);
      }
      expect(hasLinuxVoiceTools(path: bin.path), isTrue);
    },
  );

  test(
    'every app records, and Linux when parecord and ffmpeg are installed (#6038)',
    () {
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        debugLinuxVoiceToolsOverride = null;
      });
      for (final platform in TargetPlatform.values) {
        if (platform == TargetPlatform.linux) continue;
        debugDefaultTargetPlatformOverride = platform;
        expect(VoiceMessageRecorder.isSupported, isTrue, reason: '$platform');
        expect(VoiceMemoRecorder.isSupported, isTrue, reason: '$platform');
      }

      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      debugLinuxVoiceToolsOverride = false;
      expect(VoiceMessageRecorder.isSupported, isFalse);
      expect(VoiceMemoRecorder.isSupported, isFalse);

      debugLinuxVoiceToolsOverride = true;
      expect(VoiceMessageRecorder.isSupported, isTrue);
      expect(VoiceMemoRecorder.isSupported, isTrue);
    },
  );
}
