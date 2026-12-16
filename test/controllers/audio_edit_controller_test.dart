import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/audio_edit_controller.dart';
import 'package:quark/controllers/jobs_controller.dart';
import 'package:quark/models/job.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/error_text.dart';

/// #4930: the audio player renames the recording playing, never over another
/// file, and cuts a clip of it with the video viewer's trim job.
void main() {
  late StreamController<FileEvent> events;
  late JobsController jobs;
  late List<String> trims;
  late List<String> moves;
  late Set<String> existing;

  setUp(() {
    events = StreamController<FileEvent>.broadcast();
    jobs = JobsController(
      listJobs: ({required kinds}) async => const <Job>[],
      cancelJob: (id) async => throw UnimplementedError(),
      retryJob: (_) async {},
      events: () => events.stream,
      session: () => ValueNotifier('token'),
    )..start();
    trims = [];
    moves = [];
    existing = {'/Memos/memo.m4a', '/Memos/taken.m4a'};
  });

  tearDown(() async {
    jobs.dispose();
    await events.close();
  });

  AudioEditController build({Object? trimError, Object? statError}) {
    final controller = AudioEditController(
      jobs: jobs,
      trimVideo: (relPath, {serial, required startMs, required endMs}) async {
        if (trimError != null) throw trimError;
        trims.add('$relPath $serial $startMs-$endMs');
        return 7;
      },
      statFile: (path, {serial}) async {
        if (statError != null) throw statError;
        if (!existing.contains(path)) {
          throw const FilesRequestException(statusCode: 404, message: '');
        }
        return null;
      },
      moveFile: (oldPath, newPath, {oldDeviceSerial, newDeviceSerial}) async {
        moves.add('$oldPath -> $newPath on $oldDeviceSerial/$newDeviceSerial');
      },
    );
    addTearDown(controller.dispose);
    return controller;
  }

  group('rename', () {
    test('moves the file within its folder and says where', () async {
      final controller = build();

      final outcome = await controller.rename(
        relPath: 'Memos/memo.m4a',
        serial: 'USB 1',
        newName: 'groceries.m4a',
      );

      expect(moves, ['/Memos/memo.m4a -> /Memos/groceries.m4a on USB 1/USB 1']);
      expect(outcome.relPath, 'Memos/groceries.m4a');
      expect(outcome.refusal, isNull);
      expect(controller.renaming, isFalse);
    });

    test('refuses a name another file has, and moves nothing', () async {
      final controller = build();

      final outcome = await controller.rename(
        relPath: 'Memos/memo.m4a',
        newName: 'taken.m4a',
      );

      expect(outcome.refusal, Errors.fileNameTaken);
      expect(moves, isEmpty);
    });

    test('does nothing for the same name', () async {
      final controller = build();

      final outcome = await controller.rename(
        relPath: 'Memos/memo.m4a',
        newName: 'memo.m4a',
      );

      expect(outcome, (relPath: null, refusal: null));
      expect(moves, isEmpty);
    });

    test('goes no further when the name cannot be checked', () async {
      final controller = build(statError: const ApiException(500));

      final outcome = await controller.rename(
        relPath: 'Memos/memo.m4a',
        newName: 'groceries.m4a',
      );

      expect(
        outcome.refusal,
        Errors.message(const ApiException(500), 'rename the recording'),
      );
      expect(moves, isEmpty);
    });

    test('a recording with no path cannot be renamed', () async {
      final outcome = await build().rename(relPath: '', newName: 'x.m4a');

      expect(outcome.refusal, Errors.recordingPathUnknown);
    });
  });

  group('trim', () {
    test(
      'queues the range picked over the recording and closes the bar',
      () async {
        final controller = build()
          ..startTrimming()
          ..setTrimStart(0.25)
          ..setTrimEnd(0.5);

        final refusal = await controller.saveTrim(
          relPath: 'Memos/memo.m4a',
          serial: 'USB 1',
          duration: const Duration(seconds: 8),
        );

        expect(refusal, isNull);
        expect(trims, ['Memos/memo.m4a USB 1 2000-4000']);
        expect(controller.trimming, isFalse);
        expect(controller.trim.isBusy, isTrue);
      },
    );

    test('a refusal speaks of a recording, not a video', () async {
      final controller = build(trimError: const VideoRefusal('cannot_trim'))
        ..startTrimming();

      final refusal = await controller.saveTrim(
        relPath: 'Memos/memo.m4a',
        duration: const Duration(seconds: 8),
      );

      expect(refusal, Errors.cantTrimRecording);
      expect(controller.trimming, isTrue, reason: 'the range stays to retry');
    });

    test('a recording with no length yet is not queued', () async {
      final controller = build()..startTrimming();

      final refusal = await controller.saveTrim(
        relPath: 'Memos/memo.m4a',
        duration: Duration.zero,
      );

      expect(refusal, Errors.recordingTrimUnavailable);
      expect(trims, isEmpty);
    });

    test('stopping forgets the range', () {
      final controller = build()
        ..startTrimming()
        ..setTrimStart(0.4)
        ..stopTrimming();

      expect(controller.trimming, isFalse);
      expect(controller.trimStart, 0.0);
      expect(controller.trimEnd, 1.0);
    });
  });
}
