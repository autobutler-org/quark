import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/audio_decoder_io.dart';

/// #4929: a phone's decoder reads the recording from a temporary file, which
/// never outlives the measurement.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<String> paths;
  late List<List<int>> contents;

  void answer(Future<Uint8List?> Function() measure) {
    paths = [];
    contents = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(audioPeaksChannel, (call) async {
          expect(call.method, 'measure');
          final path = (call.arguments as Map)['path'] as String;
          paths.add(path);
          contents.add(File(path).readAsBytesSync());
          return measure();
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(audioPeaksChannel, null),
    );
  }

  Stream<List<int>> recording() => Stream.fromIterable([
    [1, 2],
    [3],
  ]);

  test(
    'hands over the whole file under its extension, then deletes it',
    () async {
      answer(() async => Uint8List.fromList([10, 20]));

      final peaks = await decodeAudioPeaksPlatform(
        recording(),
        'Memos/My memo.M4A',
        canceled: () => false,
      );

      expect(peaks, [10, 20]);
      expect(contents.single, [1, 2, 3]);
      expect(paths.single, endsWith('.m4a'));
      expect(File(paths.single).parent.existsSync(), isFalse);
    },
  );

  test('a file the phone cannot decode measures to nothing', () async {
    answer(() async => null);

    expect(
      await decodeAudioPeaksPlatform(
        recording(),
        'a.opus',
        canceled: () => false,
      ),
      isNull,
    );
  });

  test('a decoder failure still deletes the file', () async {
    answer(() async => throw PlatformException(code: 'broken'));

    await expectLater(
      decodeAudioPeaksPlatform(recording(), 'a.m4a', canceled: () => false),
      throwsA(isA<PlatformException>()),
    );
    expect(File(paths.single).parent.existsSync(), isFalse);
  });

  test('a canceled download is never decoded', () async {
    answer(() async => Uint8List.fromList([10]));
    var asked = 0;

    expect(
      await decodeAudioPeaksPlatform(
        recording(),
        'a.m4a',
        canceled: () => ++asked > 1,
      ),
      isNull,
    );
    expect(paths, isEmpty);
  });
}
