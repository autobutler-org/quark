import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/jobs_controller.dart';
import 'package:quark/controllers/video_edit_controller.dart';
import 'package:quark/models/job.dart';
import 'package:quark/models/video_edit_state.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  late StreamController<FileEvent> events;
  late List<Job> served;
  late JobsController jobs;

  setUp(() {
    served = [];
    events = StreamController<FileEvent>.broadcast();
    jobs = JobsController(
      listJobs: ({required kinds}) async => served,
      cancelJob: (id) async => Job(
        id: id,
        kind: JobKinds.videoEdit,
        name: 'Edit clip.mp4',
        status: JobStatus.canceled,
        createdAt: DateTime.utc(2026),
      ),
      retryJob: (_) async {},
      events: () => events.stream,
      session: () => ValueNotifier('token'),
    )..start();
  });

  tearDown(() async {
    jobs.dispose();
    await events.close();
  });

  test('loads saved state, edits draft, saves replace job, and reloads on '
      'baked rotation completion', () async {
    var loadCount = 0;
    var reloadedFile = 0;
    String? sentMode;
    int? sentDelta;
    VideoPlaybackEdits? sentEdits;

    final controller = VideoEditController(
      relPath: 'Movies/clip.mp4',
      serial: 'USB1',
      jobs: jobs,
      onFileChanged: () => reloadedFile++,
      loadVideoEdit: (relPath, {serial}) async {
        loadCount++;
        return VideoEditState(
          canBakeRotation: true,
          hasOriginal: loadCount > 1,
          hasEdits: loadCount > 1,
          edits: loadCount > 1
              ? const VideoPlaybackEdits(color: VideoColorValues(warmth: 0.3))
              : VideoPlaybackEdits.none,
        );
      },
      editVideo:
          (
            relPath, {
            serial,
            required mode,
            rotateDelta = 0,
            edits = VideoPlaybackEdits.none,
            destDir,
          }) async {
            sentMode = mode;
            sentDelta = rotateDelta;
            sentEdits = edits;
            return 42;
          },
      revertVideoEdit: (relPath, {serial}) async => true,
    );
    addTearDown(controller.dispose);

    await controller.load();
    expect(controller.canBakeRotation, isTrue);
    expect(controller.hasSavedEdits, isFalse);

    controller.enterEdit();
    expect(controller.isEditing, isTrue);
    expect(controller.hasChanges, isFalse);

    controller.turnRight();
    controller.setColor(const VideoColorValues(warmth: 0.3));
    expect(controller.pendingRotateDelta, 90);
    expect(controller.displayedEdits.rotation, 90);
    expect(controller.hasChanges, isTrue);

    final err = await controller.save(asCopy: false);
    expect(err, isNull);
    expect(sentMode, 'replace');
    expect(sentDelta, 90);
    expect(sentEdits?.color.warmth, closeTo(0.3, 1e-4));
    expect(controller.isEditing, isFalse);
    expect(controller.isBusy, isTrue);

    final completed = {
      'id': 42,
      'kind': JobKinds.videoEdit,
      'lane': 'copy',
      'name': 'Edit clip.mp4',
      'params': {
        'relPath': 'Movies/clip.mp4',
        'serial': 'USB1',
        'mode': 'replace',
      },
      'detail': {
        'relPath': 'Movies/clip.mp4',
        'mode': 'replace',
        'bakedRotation': true,
      },
      'status': 'completed',
      'progress': 1.0,
      'createdAt': '2026-12-24T00:00:00Z',
    };
    served = [Job.fromJson(completed)];
    events.add(FileEvent(kind: 'job_completed', path: '', data: completed));
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(controller.isBusy, isFalse);
    expect(reloadedFile, 1);
    expect(loadCount, 2);
    expect(controller.hasSavedEdits, isTrue);
  });

  test('revert clears saved edits and reports whether file reloaded', () async {
    final controller = VideoEditController(
      relPath: 'Movies/clip.mp4',
      jobs: jobs,
      loadVideoEdit: (relPath, {serial}) async => const VideoEditState(
        hasOriginal: true,
        hasEdits: true,
        canBakeRotation: true,
        edits: VideoPlaybackEdits(flipHorizontal: true),
      ),
      editVideo:
          (
            relPath, {
            serial,
            required mode,
            rotateDelta = 0,
            edits = VideoPlaybackEdits.none,
            destDir,
          }) async => 1,
      revertVideoEdit: (relPath, {serial}) async => true,
    );
    addTearDown(controller.dispose);

    await controller.load();
    expect(controller.hasSavedEdits, isTrue);

    final result = await controller.revert();
    expect(result.error, isNull);
    expect(result.reloadedFile, isTrue);
    expect(controller.hasSavedEdits, isFalse);
    expect(controller.displayedEdits.isIdentity, isTrue);
  });

  test('crop aspect preset snaps crop rectangle and reset restores full', () {
    final controller = VideoEditController(
      relPath: 'Movies/clip.mp4',
      jobs: jobs,
      loadVideoEdit: (relPath, {serial}) async => VideoEditState.empty,
      editVideo:
          (
            relPath, {
            serial,
            required mode,
            rotateDelta = 0,
            edits = VideoPlaybackEdits.none,
            destDir,
          }) async => 1,
      revertVideoEdit: (relPath, {serial}) async => false,
    );
    addTearDown(controller.dispose);

    controller.enterEdit();
    controller.setCropAspect(VideoCropAspect.square, sourceAspectRatio: 16 / 9);
    expect(controller.displayedEdits.crop.isFull, isFalse);
    expect(controller.displayedEdits.crop.width, closeTo(9 / 16, 1e-4));

    controller.resetCrop();
    expect(controller.displayedEdits.crop.isFull, isTrue);
    expect(controller.cropAspect, VideoCropAspect.free);
  });
}
