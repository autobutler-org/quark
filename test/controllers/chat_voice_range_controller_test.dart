import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/controllers/chat_voice_range_controller.dart';
import 'package:quark/models/chat_message.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/chat_attachment_save_io.dart';
import 'package:quark/services/chat_save_canceled.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/upload_config.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_file_picker_platform.dart';
import '../support/mp4_frames.dart';

/// Picking a range of voice messages and saving it as one file (#5839).
void main() {
  Uint8List clip(String name) =>
      File('test/testdata/voice_messages/$name').readAsBytesSync();
  final plain = clip('plain.m4a');
  final wav = clip('firefox.wav');
  final other = clip('plain_44100.m4a');

  late Map<String, Uint8List> files;
  setUp(() => files = {});

  Stream<List<int>> open(ChatOpenAttachment file) =>
      Stream.value(files[file.id]!);

  /// Voice message [id], sent on day [id] of December.
  ChatVoiceEntry entry(int id, [Uint8List? bytes]) {
    final content = files['v$id'] = bytes ?? plain;
    return (
      messageId: id,
      sentAt: DateTime(2026, 12, id),
      file: ChatOpenAttachment(
        id: 'v$id',
        name: 'Voice message.m4a',
        mime: 'audio/mp4',
        size: content.length,
        key: Uint8List(32),
        nonce: Uint8List(16),
        voice: const ChatVoiceItem(duration: Duration(seconds: 90)),
      ),
    );
  }

  HeldVoiceMessages held(List<ChatVoiceEntry> messages, {int oldestId = 1}) =>
      (oldestId: oldestId, messages: messages);

  group('the range', () {
    late ChatVoiceRangeController range;
    setUp(() => range = ChatVoiceRangeController());
    tearDown(() => range.dispose());

    List<int> ids() => [for (final e in range.range) e.messageId];

    test('runs from where it starts to the latest', () {
      range.start(3, held([entry(2), entry(3), entry(5), entry(8)]));
      expect(ids(), [3, 5, 8]);
      expect(range.duration, const Duration(seconds: 270));
      expect(range.contains('v2'), isFalse);
      expect(range.contains('v5'), isTrue);
    });

    test('ends at the one picked, on either side', () {
      range
        ..start(3, held([entry(2), entry(3), entry(5), entry(8)]))
        ..pick('v5');
      expect(ids(), [3, 5]);
      range.pick('v2');
      expect(ids(), [2, 3]);
      range.pick('v3');
      expect(ids(), [3]);
    });

    test('takes in new messages until an end is picked', () {
      final before = [entry(3), entry(5)];
      range
        ..start(3, held(before))
        ..follow(held([...before, entry(9)]));
      expect(ids(), [3, 5, 9]);
      range
        ..pick('v9')
        ..follow(held([...before, entry(9), entry(10)]));
      expect(ids(), [3, 5, 9]);
    });

    test('keeps what the timeline let go of, not what was deleted', () {
      range
        ..start(3, held([entry(3), entry(5), entry(8)]))
        ..follow(held([entry(8)], oldestId: 6));
      expect(ids(), [3, 5, 8]);
      range.follow(held([entry(5)], oldestId: 4));
      expect(ids(), [3, 5]);
      range.follow(held([], oldestId: 1));
      expect(range.isOpen, isFalse);
    });
  });

  group('saving', () {
    late ChatVoiceRangeController range;
    late List<(String, Uint8List)> saved;
    var isKept = true;

    Future<Uint8List> collect(Stream<List<int>> plaintext) async {
      final builder = BytesBuilder();
      await plaintext.forEach(builder.add);
      return builder.takeBytes();
    }

    setUp(() {
      saved = [];
      isKept = true;
      range = ChatVoiceRangeController(
        saveFile: ({required plaintext, required fileName}) async {
          saved.add((fileName, await collect(plaintext)));
          return isKept ? fileName : null;
        },
        uploadFile:
            ({
              required plaintext,
              required folder,
              required fileName,
              isCanceled,
            }) async =>
                saved.add(('$folder/$fileName', await collect(plaintext))),
      );
    });
    tearDown(() => range.dispose());

    test('joins them under the dates they were sent', () async {
      range.start(12, held([entry(12), entry(13), entry(14)]));
      final progress = <double?>[];
      range.addListener(() => progress.add(range.progress));
      expect(await range.saveToDevice(open), (saved: 3, total: 3));

      final (name, file) = saved.single;
      expect(name, 'Voice messages 2026-12-12 to 2026-12-14.m4a');
      expect(mp4Frames(file).frames, hasLength(3 * 53));
      expect(progress, containsAllInOrder([0, closeTo(1 / 3, 0.01), 1, null]));
      expect(range.isSaving, isFalse);
      expect(range.isOpen, isTrue);
    });

    test('joins Firefox WAV clips as a .wav file (#6040)', () async {
      range.start(1, held([entry(1, wav), entry(2, wav)]));
      expect(await range.saveToDevice(open), (saved: 2, total: 2));
      final (name, file) = saved.single;
      expect(name, 'Voice messages 2026-12-01 to 2026-12-02.wav');
      expect(String.fromCharCodes(file.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(file.sublist(8, 12)), 'WAVE');
    });

    test('says how many a mixed format leaves', () async {
      range.start(1, held([entry(1, wav), entry(2), entry(3), entry(4)]));
      expect(await range.saveToFolder(open, '/Notes'), (saved: 3, total: 4));
      expect(
        saved.single.$1,
        '/Notes/Voice messages 2026-12-01 to 2026-12-04.m4a',
      );
      expect(mp4Frames(saved.single.$2).frames, hasLength(3 * 53));
    });

    test('saves the largest group when the first is the odd one', () async {
      range.start(1, held([entry(1, other), entry(2), entry(3)]));
      expect(await range.saveToDevice(open), (saved: 2, total: 3));
      final result = mp4Frames(saved.single.$2);
      expect(result.sampleRate, 48000);
      expect(result.frames, hasLength(2 * 53));

      saved.clear();
      range.start(1, held([entry(1), entry(2, wav), entry(3, wav)]));
      expect(await range.saveToDevice(open), (saved: 2, total: 3));
      expect(saved.single.$1, 'Voice messages 2026-12-01 to 2026-12-03.wav');
    });

    test('fails when none can be joined, and stays picked', () async {
      range.start(1, held([entry(1, Uint8List(16))]));
      await expectLater(
        range.saveToDevice(open),
        throwsA(isA<MessageException>()),
      );
      expect(range.isOpen, isTrue);
      expect(range.isSaving, isFalse);
    });

    test('a save dialog closed is a cancel', () async {
      isKept = false;
      range.start(1, held([entry(1)]));
      expect(await range.saveToDevice(open), isNull);
      expect(range.isOpen, isTrue);
    });
  });

  group('canceling', () {
    late Directory temp;
    late Directory chosen;
    late ChatVoiceRangeController range;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('voice-range-temp');
      chosen = Directory.systemTemp.createTempSync('voice-range-chosen');
      range = ChatVoiceRangeController(
        saveFile: saveChatAttachmentToDevicePlatform,
        uploadFile:
            ({
              required plaintext,
              required folder,
              required fileName,
              isCanceled,
            }) => uploadChatAttachmentToFolderPlatform(
              plaintext: plaintext,
              folder: folder,
              fileName: fileName,
              isCanceled: isCanceled!,
            ),
      );
      FilePickerPlatform.instance = FakeFilePickerPlatform(chosen);
    });
    tearDown(() {
      range.dispose();
      temp.deleteSync(recursive: true);
      chosen.deleteSync(recursive: true);
    });

    /// Runs [body] with the app's temporary storage in [temp].
    Future<void> inTemp(Future<void> Function() body) =>
        IOOverrides.runZoned(body, getSystemTempDirectory: () => temp);

    /// Waits for [condition], which real file work leads to.
    Future<void> until(bool Function() condition) async {
      for (var i = 0; i < 500 && !condition(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(condition(), isTrue);
    }

    test(
      'a stalled download leaves no file anywhere',
      () => inTemp(() async {
        final stalled = StreamController<List<int>>();
        range.start(1, held([entry(1), entry(2)]));
        final saving = range.saveToDevice(
          (file) => file.id == 'v1' ? open(file) : stalled.stream,
        );
        await until(
          () => temp
              .listSync(recursive: true)
              .whereType<File>()
              .any((file) => file.lengthSync() > 1000),
        );
        range.cancel();
        expect(range.isSaving, isFalse);
        expect(await saving, isNull);
        expect(temp.listSync(), isEmpty);
        expect(chosen.listSync(), isEmpty);
        expect(range.isOpen, isTrue);
        unawaited(stalled.close());
      }),
    );

    test(
      'a save that runs to its end leaves only the file',
      () => inTemp(
        () async {
          range.start(1, held([entry(1), entry(2)]));
          expect(await range.saveToDevice(open), (saved: 2, total: 2));
          expect(temp.listSync(), isEmpty);
          expect(
            chosen.listSync().single.path,
            endsWith('Voice messages 2026-12-01 to 2026-12-02.m4a'),
          );
        },
        // The phones' save goes through a plugin.
      ),
      testOn: 'mac-os || linux || windows',
    );

    test(
      'an upload that lands anyway is deleted there',
      () => inTemp(() async {
        final requests = <String>[];
        final landing = Completer<void>();
        sharedHttpClientFactory = () => MockClient((request) async {
          requests.add('${request.method} ${request.url.path}');
          if (request.method == 'DELETE') {
            expect(
              request.url.queryParameters['filePaths'],
              'Notes/voices.m4a',
            );
            return http.Response('{}', 200);
          }
          await landing.future;
          return http.Response(
            jsonEncode({
              'paths': ['Notes/voices.m4a'],
            }),
            200,
          );
        });
        resetSharedHttpClient();
        range.start(1, held([entry(1)]));
        final saving = range.saveToFolder(open, '/Notes');
        await until(() => requests.isNotEmpty);
        expect(range.canCancel, isTrue);
        range.cancel();
        landing.complete();
        expect(await saving, isNull);
        expect(requests, [startsWith('POST'), startsWith('DELETE')]);
        expect(temp.listSync(), isEmpty);
      }),
    );

    test(
      'a chunked upload stops and drops its session',
      () => inTemp(() async {
        final requests = <String>[];
        var canceled = false;
        sharedHttpClientFactory = () => MockClient((request) async {
          requests.add(request.method);
          switch (request.method) {
            case 'POST':
              return http.Response('{"sessionId":"s","offset":0}', 200);
            case 'PUT':
              canceled = true;
              return http.Response(
                '{"offset":${UploadConfig.chunkSizeBytes},"complete":false}',
                200,
              );
            default:
              return http.Response('{}', 200);
          }
        });
        resetSharedHttpClient();
        await expectLater(
          uploadChatAttachmentToFolderPlatform(
            plaintext: Stream.value(Uint8List(UploadConfig.chunkSizeBytes * 3)),
            folder: '/',
            fileName: 'voices.m4a',
            isCanceled: () => canceled,
          ),
          throwsA(isA<ChatSaveCanceled>()),
        );
        expect(requests, ['POST', 'PUT', 'DELETE']);
        expect(temp.listSync(), isEmpty);
      }),
    );
  });
}
