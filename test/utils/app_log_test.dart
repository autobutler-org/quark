import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/utils/app_log.dart';
import 'package:quark/utils/app_log_config.dart';
import 'package:quark/utils/app_log_sink.dart';

class _MemorySink implements AppLogSink {
  final entries = <String>[];

  @override
  bool get persists => true;

  @override
  void write(String entry) => entries.add(entry);

  @override
  Future<String> read() async => entries.join();
}

class _Unprintable {
  @override
  String toString() => throw StateError('no');
}

void main() {
  late _MemorySink sink;
  late AppLog log;

  setUp(() {
    sink = _MemorySink();
    log = AppLog(sink: sink, now: () => DateTime.utc(2026, 10, 9, 12, 30));
  });

  test('an entry is one stamped line with its level', () {
    log.info('App started');

    expect(sink.entries, ['2026-10-09T12:30:00.000Z INFO App started\n']);
  });

  test('an error entry carries the error and its stack', () {
    log.error(
      'Upload failed',
      StateError('boom'),
      StackTrace.fromString('#0 main (file.dart:1)\n'),
    );

    expect(
      sink.entries.single,
      '2026-10-09T12:30:00.000Z ERROR Upload failed\n'
      'Bad state: boom\n'
      '#0 main (file.dart:1)\n',
    );
  });

  test('an entry longer than the cap is cut', () {
    log.info('x' * (AppLogConfig.maxEntryChars * 2));

    expect(
      sink.entries.single.length,
      lessThan(AppLogConfig.maxEntryChars + 64),
    );
    expect(sink.entries.single, endsWith('…\n'));
  });

  test('an error that cannot be printed is dropped, not thrown', () {
    expect(() => log.error('Failed', _Unprintable()), returnsNormally);
    expect(sink.entries, isEmpty);
  });

  test('credentials never reach the sink', () {
    log.error(
      'Request failed',
      Exception(
        'GET https://ada:hunter2@quark.local$apiBasePath/files?token=abc123&path=/a '
        'Authorization: Bearer eyJhbGciOi.payload.sig '
        '{"password": "correct horse", "refresh_token":"r3fr3sh"} '
        'Cookie: session=deadbeef',
      ),
    );

    final entry = sink.entries.single;
    for (final secret in [
      'hunter2',
      'abc123',
      'eyJhbGciOi',
      'correct horse',
      'r3fr3sh',
      'deadbeef',
    ]) {
      expect(entry, isNot(contains(secret)), reason: secret);
    }
    // What makes the entry worth reading is still there.
    expect(
      entry,
      contains('https://[redacted]@quark.local$apiBasePath/files/[path]'),
    );
  });

  group('what never leaves the device (#1822)', () {
    // Each case is something a user owns, inside text an error could carry.
    // The secret must be gone; the rest says what went wrong.
    const cases = <String, (String, String, String)>{
      'a session token in a query': (
        'GET https://quark.local$apiBasePath/photos?token=s3ss10n failed',
        's3ss10n',
        'GET https://quark.local$apiBasePath/photos/[path] failed',
      ),
      'a password in a JSON body': (
        '400: {password: hunter2}',
        'hunter2',
        '400: {password: [redacted]}',
      ),
      'a bearer token': (
        'sent Bearer eyJhbGciOi.payload.sig',
        'eyJhbGciOi',
        'sent Bearer [redacted]',
      ),
      'an API key': (
        'client api_key=sk_live_987654 failed',
        'sk_live_987654',
        'client api_key=[redacted] failed',
      ),
      'a vault key': (
        'unlock vault_key: vault_key_998877 failed',
        'vault_key_998877',
        'unlock vault_key: [redacted] failed',
      ),
      'a private key': (
        'loaded private-key=private_key_12345',
        'private_key_12345',
        'loaded private-key=[redacted]',
      ),
      'a file name in a URL path': (
        'GET https://quark.local$apiBasePath/files/Family/Grandma.jpg: 404',
        'Grandma',
        'GET https://quark.local$apiBasePath/files/[path]: 404',
      ),
      'a folder path on the device': (
        'PathNotFoundException: Cannot open file, path = /home/ada/Taxes/2026',
        'Taxes',
        'PathNotFoundException: Cannot open file, path = [path]',
      ),
      'a Windows path': (
        r'Cannot open C:\Users\ada\Documents\will.docx',
        'will',
        'Cannot open [path]',
      ),
      'a bare file name': (
        'Could not decode IMG_20261201_birthday.HEIC',
        'birthday',
        'Could not decode [file]',
      ),
      'a quoted file name': (
        "Invalid argument(s): 'Letter to Sam.pdf'",
        'Sam',
        "Invalid argument(s): '[text]'",
      ),
      'chat message text': (
        'Send failed for {"text": "Happy birthday, Sam! Love, Mom"}',
        'birthday',
        'Send failed for {"[text]": "[text]"}',
      ),
      'a file URI in a stack frame': (
        '#3 main (file:///home/ada/notes/diary.dart:12:5)',
        'diary',
        '#3 main (file:///[path])',
      ),
    };
    cases.forEach((name, c) {
      final (text, secret, expected) = c;
      test('scrubs $name', () {
        final scrubbed = redactLogText(text);
        expect(scrubbed, isNot(contains(secret)));
        expect(scrubbed, expected);
        // Scrubbing again before sharing changes nothing.
        expect(redactLogText(scrubbed), scrubbed);
      });
    });

    test('a FormatException keeps what went wrong, not the text it read', () {
      log.error(
        'Could not read a message',
        const FormatException('Unexpected character', 'Meet me at noon', 3),
      );

      expect(sink.entries.single, isNot(contains('noon')));
      expect(
        sink.entries.single,
        contains('FormatException: Unexpected character (at offset 3)'),
      );
    });

    test(
      'sharing scrubs entries an older build wrote before scrubbing',
      () async {
        sink.entries.add('INFO opened /home/ada/Photos/beach.jpg\n');

        expect(await log.readForSharing(), 'INFO opened [path]\n');
      },
    );

    test(
      'sharing caps the output size and keeps the newest complete lines',
      () async {
        final capped = AppLog(sink: sink, maxShareBytes: 30);
        sink.entries.addAll([
          '2026-01-01 INFO oldest\n',
          '2026-01-02 INFO middle\n',
          '2026-01-03 INFO newest\n',
        ]);

        final shared = await capped.readForSharing();
        expect(utf8.encode(shared).length, lessThanOrEqualTo(30));
        expect(shared, '2026-01-03 INFO newest\n');
      },
    );

    test(
      'sharing cap respects UTF-8 boundaries when cutting a single long line',
      () async {
        final capped = AppLog(sink: sink, maxShareBytes: 8);
        sink.entries.add('${'é' * 5}\n');

        final shared = await capped.readForSharing();
        expect(utf8.encode(shared).length, lessThanOrEqualTo(8));
        expect(shared, '${'é' * 3}\n');
      },
    );
  });

  test('redaction leaves ordinary text alone', () {
    for (final text in [
      "Couldn't load your photos: 404 after 3 tries",
      'Startup: first frame 812ms after main (settings 40ms, 1/2 done)',
      'SocketException: Connection refused, address = 192.168.1.5, port = 80',
      '#0 main (package:quark/main.dart:44:5)',
      '2026-10-09T12:30:00.000Z INFO App started',
    ]) {
      expect(redactLogText(text), text);
    }
  });

  group('guard', () {
    late List<FlutterErrorDetails> presented;

    setUp(() {
      final original = FlutterError.onError;
      addTearDown(() => FlutterError.onError = original);
      presented = [];
      FlutterError.onError = presented.add;
    });

    test('records an error Flutter reports and still presents it', () {
      log.guard(() async {});

      FlutterError.reportError(
        FlutterErrorDetails(
          exception: StateError('bad build'),
          library: 'widgets library',
        ),
      );

      expect(
        sink.entries.single,
        contains(
          'ERROR Uncaught error in widgets library\nBad state: bad build',
        ),
      );
      expect(presented.single.exception, isStateError);
    });

    test('records an error that escapes an async gap', () async {
      log.guard(() async {
        await Future<void>.delayed(Duration.zero);
        throw StateError('late');
      });

      // A busy machine reports it late, so wait for the report itself.
      for (var i = 0; i < 200 && presented.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      expect(sink.entries.single, contains('Bad state: late'));
      expect(presented.single.exception, isStateError);
    });
  });
}
