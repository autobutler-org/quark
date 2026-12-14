import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/jobs_controller.dart';
import 'package:quark/controllers/trim_controller.dart';
import 'package:quark/models/job.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';

/// A trim job as the Quark sends it.
Map<String, dynamic> _trimJob(
  int id, {
  required String status,
  double progress = 0,
  Map<String, Object?>? detail,
}) => {
  'id': id,
  'kind': JobKinds.videoTrim,
  'lane': 'copy',
  'name': 'Trim clip.mp4',
  'params': {
    'relPath': 'videos/clip.mp4',
    'serial': '',
    'startMs': 1800,
    'endMs': 3500,
  },
  'detail': ?detail,
  'status': status,
  'progress': progress,
  'createdAt': '2026-12-12T10:00:00Z',
};

/// The video viewer's Save Clip from queueing to the job's end (#3426): the
/// progress the bar shows, a Cancel that reaches the job, and letting go once
/// the job ends, whichever way.
void main() {
  late StreamController<FileEvent> events;
  late List<Job> served;
  late List<int> canceled;
  late JobsController jobs;

  setUp(() {
    events = StreamController<FileEvent>.broadcast();
    served = [];
    canceled = [];
    jobs = JobsController(
      listJobs: ({required kinds}) async => served,
      cancelJob: (id) async {
        canceled.add(id);
        return Job.fromJson(_trimJob(id, status: 'canceled'));
      },
      retryJob: (_) async {},
      events: () => events.stream,
      session: () => ValueNotifier('token'),
    )..start();
  });

  tearDown(() async {
    jobs.dispose();
    await events.close();
  });

  void emit(String kind, Map<String, dynamic> job) =>
      events.add(FileEvent(kind: kind, path: '', data: job));

  TrimController build({TrimVideoFn? trimVideo}) {
    final controller = TrimController(
      trimVideo:
          trimVideo ??
          (relPath, {serial, required startMs, required endMs}) async => 7,
      jobs: jobs,
    );
    addTearDown(controller.dispose);
    return controller;
  }

  Future<void> start(TrimController controller) async {
    final refusal = await controller.start(
      relPath: 'videos/clip.mp4',
      startMs: 1800,
      endMs: 3500,
    );
    expect(refusal, isNull);
  }

  test('queues the trim with the window asked for', () async {
    final sent = <String>[];
    final controller = build(
      trimVideo: (relPath, {serial, required startMs, required endMs}) async {
        sent.add('$relPath $serial $startMs-$endMs');
        return 7;
      },
    );

    await controller.start(
      relPath: 'videos/clip.mp4',
      serial: 'USB 1',
      startMs: 1800,
      endMs: 3500,
    );

    expect(sent, ['videos/clip.mp4 USB 1 1800-3500']);
    expect(controller.isBusy, isTrue);
  });

  test('shows no progress until the job runs, then its progress', () async {
    final controller = build();
    await start(controller);
    expect(controller.progress, isNull);

    emit('job_queued', _trimJob(7, status: 'pending'));
    await pumpEventQueue();
    expect(controller.progress, isNull);

    emit('job_progress', _trimJob(7, status: 'running', progress: 0.4));
    await pumpEventQueue();
    expect(controller.progress, 0.4);
    expect(controller.isBusy, isTrue);
  });

  test('lets go once the job completes', () async {
    final controller = build();
    await start(controller);
    emit('job_progress', _trimJob(7, status: 'running', progress: 0.9));
    await pumpEventQueue();

    served = [
      Job.fromJson(
        _trimJob(
          7,
          status: 'completed',
          progress: 1,
          detail: {'relPath': 'videos/clip_trimmed.mp4', 'actualStartMs': 1800},
        ),
      ),
    ];
    emit('job_completed', _trimJob(7, status: 'completed', progress: 1));
    await pumpEventQueue();

    expect(controller.isBusy, isFalse);
    expect(controller.progress, isNull);
  });

  test('a job that ended before the reply is read is let go', () async {
    served = [Job.fromJson(_trimJob(7, status: 'completed', progress: 1))];
    final controller = build();
    await start(controller);
    await pumpEventQueue();

    expect(controller.isBusy, isFalse);
  });

  test('a job that leaves the list after it was listed is let go', () async {
    final controller = build();
    await start(controller);
    emit('job_progress', _trimJob(7, status: 'running', progress: 0.2));
    await pumpEventQueue();
    expect(controller.isBusy, isTrue);

    // A resync finds the job gone, pruned or no longer visible.
    served = [];
    events.add(const FileEvent(kind: 'resync', path: ''));
    await pumpEventQueue();

    expect(controller.isBusy, isFalse);
  });

  test('Cancel cancels the job and lets go of it', () async {
    final controller = build();
    await start(controller);
    emit('job_progress', _trimJob(7, status: 'running', progress: 0.3));
    await pumpEventQueue();

    final pending = controller.cancel();
    expect(controller.isCanceling, isTrue);
    expect(await pending, isNull);

    expect(canceled, [7]);
    expect(controller.isCanceling, isFalse);
    expect(controller.isBusy, isFalse);
  });

  test('a refused trim is Errors copy and leaves nothing busy', () async {
    final controller = build(
      trimVideo: (relPath, {serial, required startMs, required endMs}) =>
          throw const ApiException(422),
    );

    final refusal = await controller.start(
      relPath: 'videos/clip.mp4',
      startMs: 1800,
      endMs: 3500,
    );

    expect(refusal, Errors.trim(const ApiException(422)));
    expect(controller.isBusy, isFalse);
  });

  test('a second start while one is busy does nothing', () async {
    var calls = 0;
    final controller = build(
      trimVideo: (relPath, {serial, required startMs, required endMs}) async {
        calls++;
        return 7;
      },
    );
    await start(controller);
    await start(controller);

    expect(calls, 1);
  });
}
