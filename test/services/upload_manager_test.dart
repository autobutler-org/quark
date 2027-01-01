import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/models/upload_conflict.dart';
import 'package:quark/models/upload_session.dart';
import 'package:quark/services/resumable_upload_service.dart';
import 'package:quark/services/upload_batch.dart';
import 'package:quark/services/upload_manager.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/upload_session_record.dart';
import 'package:quark/utils/upload_tree_utils.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_resumable_upload.dart';

/// An upload must outlive the folder it was started from.
void main() {
  PendingUpload upload(String name, {String relativeDir = ''}) {
    return PendingUpload(
      relativeDir: relativeDir,
      name: name,
      build: () async =>
          http.MultipartFile.fromBytes('files', _bytes, filename: name),
    );
  }

  UploadManager makeManager({
    Future<void> Function(
      String path,
      List<http.MultipartFile> files,
      String? serial,
      UploadConflictChoice? conflict,
    )?
    onSend,
    ThumbnailSender? thumbnailSender,
    ResumableUploadClient? sessionClient,
    UploadSessionStore? sessionStore,
    int concurrency = 1,
    int maxAttempts = kMaxUploadAttempts,
    int maxChunkAttempts = 3,
    int maxConsecutiveFailures = kMaxConsecutiveUploadFailures,
    Duration attemptTimeout = kUploadAttemptTimeout,
    int? chunkSizeBytes,
    int? chunkedThresholdBytes,
  }) => UploadManager.forTesting(
    sender:
        ({
          required currentPath,
          required selectedFiles,
          serial,
          conflict,
        }) async {
          await onSend?.call(currentPath, selectedFiles, serial, conflict);
        },
    thumbnailSender: thumbnailSender,
    sessionClient: sessionClient,
    sessionStore: sessionStore,
    concurrency: concurrency,
    maxAttempts: maxAttempts,
    maxChunkAttempts: maxChunkAttempts,
    maxConsecutiveFailures: maxConsecutiveFailures,
    attemptTimeout: attemptTimeout,
    chunkSizeBytes: chunkSizeBytes ?? 8,
    chunkedThresholdBytes: chunkedThresholdBytes ?? 8,
    chunkRetryBackoff: Duration.zero,
  );

  Future<UploadBatchResult> runBatch(
    UploadManager manager,
    List<PendingUpload> uploads, {
    String uploadPath = '',
    String? serial,
    String? note,
  }) async {
    final done = manager.results.first;
    manager.enqueue(
      uploads: uploads,
      uploadPath: uploadPath,
      serial: serial,
      note: note,
    );
    return done;
  }

  test('sends every queued file to its own directory', () async {
    final sent = <String>[];
    final manager = makeManager(
      onSend: (currentPath, selectedFiles, serial, conflict) async {
        sent.add('$currentPath/${selectedFiles.single.filename}');
      },
    );

    final done = manager.results.first;
    manager.enqueue(
      uploads: [
        upload('a.jpg', relativeDir: 'photos/2024'),
        upload('cover.png', relativeDir: 'photos'),
      ],
      uploadPath: '/vacation',
    );

    await done;

    expect(sent, ['/vacation/photos/2024/a.jpg', '/vacation/photos/cover.png']);
  });

  test('keeps running after every listener has gone away', () async {
    // The navigation case: the page that started the upload is disposed and
    // stops listening. The upload is not the page's to cancel.
    final completers = <Completer<void>>[];
    final manager = makeManager(
      onSend: (currentPath, selectedFiles, serial, conflict) {
        final completer = Completer<void>();
        completers.add(completer);
        return completer.future;
      },
    );

    var notifications = 0;
    void listener() => notifications++;
    manager.addListener(listener);

    final done = manager.results.first;
    manager.enqueue(
      uploads: [upload('a.txt'), upload('b.txt'), upload('c.txt')],
      uploadPath: '/docs',
    );

    await pumpEventQueue();
    completers.first.complete();
    await pumpEventQueue();

    // Page disposed mid-upload.
    manager.removeListener(listener);
    final seenBeforeLeaving = notifications;

    // Drain the rest with nobody watching. The sender appends to `completers`
    // as each new file starts, so take a snapshot each pass rather than
    // iterating a list that is still growing.
    while (completers.length < 3 || completers.any((c) => !c.isCompleted)) {
      for (final completer in List.of(completers)) {
        if (!completer.isCompleted) completer.complete();
      }
      await pumpEventQueue();
    }

    final result = await done;

    expect(result.total, 3, reason: 'all three files were sent');
    expect(result.failed, 0);
    expect(completers, hasLength(3));
    expect(
      notifications,
      seenBeforeLeaving,
      reason: 'a detached page stops hearing, it does not stop the upload',
    );
  });

  test('reports progress as files complete', () async {
    final seen = <int>[];
    final manager = makeManager(
      onSend: (currentPath, selectedFiles, serial, conflict) async {},
    );
    manager.addListener(() {
      if (manager.isUploading) seen.add(manager.completed);
    });

    final done = manager.results.first;
    manager.enqueue(
      uploads: [upload('a.txt'), upload('b.txt')],
      uploadPath: '',
    );
    await done;

    expect(seen, containsAllInOrder([1, 2]));
  });

  test('extends the run instead of starting a second one', () async {
    final completers = <Completer<void>>[];
    final manager = makeManager(
      onSend: (currentPath, selectedFiles, serial, conflict) {
        final completer = Completer<void>();
        completers.add(completer);
        return completer.future;
      },
    );

    final done = manager.results.first;
    manager.enqueue(uploads: [upload('a.txt')], uploadPath: '');
    await pumpEventQueue();
    manager.enqueue(uploads: [upload('b.txt')], uploadPath: '');

    expect(manager.total, 2, reason: 'one run covering both enqueues');

    while (completers.length < 2) {
      for (final c in completers) {
        if (!c.isCompleted) c.complete();
      }
      await pumpEventQueue();
    }
    for (final c in completers) {
      if (!c.isCompleted) c.complete();
    }

    final result = await done;
    expect(result.total, 2);
    expect(manager.isUploading, isFalse);
  });

  test(
    'a file that fails does not take the rest of the batch with it',
    () async {
      final sent = <String>[];
      final manager = makeManager(
        // One attempt each: retries are covered separately, and this is about
        // what happens to the other files when one is beyond saving.
        maxAttempts: 1,
        onSend: (currentPath, selectedFiles, serial, conflict) async {
          final name = selectedFiles.single.filename!;
          if (name == 'a.txt') throw Exception('network down');
          sent.add(name);
        },
      );

      final done = manager.results.first;
      manager.enqueue(
        uploads: [upload('a.txt'), upload('b.txt'), upload('c.txt')],
        uploadPath: '',
      );
      final result = await done;

      expect(sent, unorderedEquals(['b.txt', 'c.txt']));
      expect(result.failed, 1);
      expect(result.succeeded, 2);
    },
  );

  test('carries a cap note through to the end', () async {
    final manager = makeManager(
      onSend: (currentPath, selectedFiles, serial, conflict) async {},
    );

    final done = manager.results.first;
    manager.enqueue(
      uploads: [upload('a.txt')],
      uploadPath: '',
      note: 'Stopped at the first 2000 files',
    );
    final result = await done;

    // Reported once it is over, never as a prompt beforehand.
    expect(result.note, 'Stopped at the first 2000 files');
  });

  // #6090: Files keeps the Upload button live while an upload runs, so a
  // second pick joins the running queue rather than waiting for it.
  group('a pick while an upload runs', () {
    /// A manager whose sends wait for [gate] to release them, so a test can
    /// enqueue a second pick while the first is still in flight.
    ({UploadManager manager, List<String> sent, Completer<void> gate}) held() {
      final sent = <String>[];
      final gate = Completer<void>();
      final manager = makeManager(
        onSend: (currentPath, selectedFiles, serial, conflict) async {
          await gate.future;
          sent.add(
            '${serial ?? 'internal'}:$currentPath/'
            '${selectedFiles.single.filename}',
          );
        },
      );
      return (manager: manager, sent: sent, gate: gate);
    }

    test('goes to the folder and device it was picked in, in the same run, '
        'and the one report counts both picks', () async {
      final (:manager, :sent, :gate) = held();
      final results = <UploadBatchResult>[];
      final sub = manager.results.listen(results.add);
      addTearDown(sub.cancel);

      manager.enqueue(
        uploads: [for (var i = 0; i < 3; i++) upload('first$i.jpg')],
        uploadPath: '/photos',
      );
      await pumpEventQueue();
      expect(manager.isUploading, isTrue);
      expect(manager.total, 3);

      manager.enqueue(
        uploads: [upload('second.txt'), upload('third.txt')],
        uploadPath: '/docs',
        serial: 'usb-1',
      );
      expect(manager.total, 5, reason: 'the count grows by the files added');

      gate.complete();
      while (manager.isUploading) {
        await pumpEventQueue();
      }

      expect(results, hasLength(1), reason: 'no second run, one report');
      expect(results.single.total, 5);
      expect(results.single.succeeded, 5);
      expect(sent, [
        'internal:/photos/first0.jpg',
        'internal:/photos/first1.jpg',
        'internal:/photos/first2.jpg',
        'usb-1:/docs/second.txt',
        'usb-1:/docs/third.txt',
      ]);
    });

    test('keeps the cap note from every pick', () async {
      final (:manager, sent: _, :gate) = held();
      final done = manager.results.first;

      manager.enqueue(
        uploads: [upload('a.txt')],
        uploadPath: '',
        note: 'Stopped at the first 2000 files',
      );
      await pumpEventQueue();
      manager.enqueue(uploads: [upload('b.txt')], uploadPath: '');
      manager.enqueue(
        uploads: [upload('c.txt')],
        uploadPath: '',
        note: 'Skipped 2 folders nested deeper than 32 levels',
      );
      gate.complete();

      expect(
        (await done).note,
        'Stopped at the first 2000 files; '
        'Skipped 2 folders nested deeper than 32 levels',
      );
    });

    test('cancel drops what the later pick had not started', () async {
      final (:manager, :sent, :gate) = held();
      final done = manager.results.first;

      manager.enqueue(
        uploads: [upload('a.txt'), upload('b.txt')],
        uploadPath: '',
      );
      await pumpEventQueue();
      manager.enqueue(
        uploads: [upload('c.txt'), upload('d.txt')],
        uploadPath: '',
      );
      manager.cancel();
      gate.complete();

      final result = await done;
      expect(result.cancelled, isTrue);
      expect(result.total, 4);
      expect(sent, ['internal:/a.txt']);
      expect(result.skipped, 3);
    });

    test(
      'a "do the same" answer covers only the pick it was given in',
      () async {
        final asked = <(String, bool)>[];
        final conflicts = <String, UploadConflictChoice?>{};
        final gate = Completer<void>();
        final manager = makeManager(
          onSend: (currentPath, selectedFiles, serial, conflict) async {
            await gate.future;
            final name = selectedFiles.single.filename!;
            if (conflict == null) throw const ApiException(409, 'upload');
            conflicts[name] = conflict;
          },
        );
        manager.conflictResolver =
            (fileName, {required offerApplyToAll}) async {
              asked.add((fileName, offerApplyToAll));
              return UploadConflictAnswer(
                choice: fileName.startsWith('first')
                    ? UploadConflictChoice.replace
                    : UploadConflictChoice.keepBoth,
                applyToAll: true,
              );
            };
        final done = manager.results.first;

        manager.enqueue(
          uploads: [upload('first0.jpg'), upload('first1.jpg')],
          uploadPath: '',
        );
        await pumpEventQueue();
        manager.enqueue(
          uploads: [upload('later0.jpg'), upload('later1.jpg')],
          uploadPath: '',
        );
        manager.enqueue(uploads: [upload('lone.jpg')], uploadPath: '');
        gate.complete();
        final result = await done;

        // Asked once per pick, never carried from the first into the others. A
        // pick of one file has no rest to stand for, so no tick box.
        expect(asked, [
          ('first0.jpg', true),
          ('later0.jpg', true),
          ('lone.jpg', false),
        ]);
        expect(conflicts, {
          'first0.jpg': UploadConflictChoice.replace,
          'first1.jpg': UploadConflictChoice.replace,
          'later0.jpg': UploadConflictChoice.keepBoth,
          'later1.jpg': UploadConflictChoice.keepBoth,
          'lone.jpg': UploadConflictChoice.keepBoth,
        });
        expect(result.succeeded, 5);
      },
    );
  });

  group('concurrency', () {
    test('sends several at once instead of one at a time', () async {
      var inFlight = 0;
      var peak = 0;
      final gate = Completer<void>();
      final manager = makeManager(
        concurrency: 3,
        onSend: (currentPath, selectedFiles, serial, conflict) async {
          inFlight++;
          peak = peak > inFlight ? peak : inFlight;
          await gate.future;
          inFlight--;
        },
      );

      final done = manager.results.first;
      manager.enqueue(
        uploads: List.generate(9, (i) => upload('f$i.txt')),
        uploadPath: '',
      );

      await pumpEventQueue();
      expect(peak, 3, reason: 'the whole pool is working, not one worker');

      gate.complete();
      final result = await done;
      expect(result.total, 9);
      expect(result.failed, 0);
    });

    test('never exceeds the pool size', () async {
      var inFlight = 0;
      var peak = 0;
      final gates = <Completer<void>>[];
      final manager = makeManager(
        concurrency: 2,
        onSend: (currentPath, selectedFiles, serial, conflict) async {
          inFlight++;
          peak = peak > inFlight ? peak : inFlight;
          final gate = Completer<void>();
          gates.add(gate);
          await gate.future;
          inFlight--;
        },
      );

      final done = manager.results.first;
      manager.enqueue(
        uploads: List.generate(8, (i) => upload('f$i.txt')),
        uploadPath: '',
      );

      // Release them a few at a time; the cap must hold throughout, not just
      // at the start.
      while (peak < 2 || gates.any((g) => !g.isCompleted)) {
        for (final gate in List.of(gates)) {
          if (!gate.isCompleted) gate.complete();
        }
        await pumpEventQueue();
      }

      final result = await done;
      expect(result.total, 8);
      expect(peak, lessThanOrEqualTo(2), reason: 'bounded, not unbounded');
      expect(gates, hasLength(8), reason: 'every file was still sent');
    });

    test('one slow file does not hold the pool behind it', () async {
      // The reason for a shared queue rather than fixed batches: a batch runs
      // at the speed of its slowest member.
      final slow = Completer<void>();
      final finished = <String>[];
      final manager = makeManager(
        concurrency: 2,
        onSend: (currentPath, selectedFiles, serial, conflict) async {
          final name = selectedFiles.single.filename!;
          if (name == 'slow.txt') {
            await slow.future;
          }
          finished.add(name);
        },
      );

      final done = manager.results.first;
      manager.enqueue(
        uploads: [
          upload('slow.txt'),
          upload('a.txt'),
          upload('b.txt'),
          upload('c.txt'),
        ],
        uploadPath: '',
      );

      await pumpEventQueue();
      expect(
        finished,
        containsAll(['a.txt', 'b.txt', 'c.txt']),
        reason: 'the other worker kept going past the stuck file',
      );

      slow.complete();
      final result = await done;
      expect(result.total, 4);
      expect(result.failed, 0);
    });

    test('a failure in one worker does not stop the others', () async {
      final manager = makeManager(
        concurrency: 3,
        onSend: (currentPath, selectedFiles, serial, conflict) async {
          if (selectedFiles.single.filename == 'bad.txt') {
            throw Exception('network down');
          }
        },
      );

      final done = manager.results.first;
      manager.enqueue(
        uploads: [
          upload('a.txt'),
          upload('bad.txt'),
          upload('b.txt'),
          upload('c.txt'),
        ],
        uploadPath: '',
      );
      final result = await done;

      expect(result.total, 4);
      expect(result.failed, 1);
      expect(result.succeeded, 3);
    });
  });

  group('failure path', () {
    test('retries a file before giving up on it', () async {
      var attempts = 0;
      final manager = makeManager(
        concurrency: 1,
        onSend: (currentPath, selectedFiles, serial, conflict) async {
          attempts++;
          if (attempts < 3) throw Exception('server busy');
        },
      );

      final done = manager.results.first;
      manager.enqueue(uploads: [upload('a.txt')], uploadPath: '');
      final result = await done;

      expect(attempts, 3, reason: 'a struggling server usually lands on retry');
      expect(result.failed, 0);
    });

    test(
      'a file that never responds fails instead of holding a worker',
      () async {
        // The Raspberry Pi case: the server accepts the request and then stops
        // answering. Nothing can abort the request, so the timeout is what frees
        // the worker — without it the batch never ends and the UI never unlocks.
        final manager = makeManager(
          concurrency: 1,
          attemptTimeout: const Duration(milliseconds: 50),
          maxAttempts: 1,
          onSend: (currentPath, selectedFiles, serial, conflict) =>
              Completer<void>().future,
        );

        final done = manager.results.first;
        manager.enqueue(uploads: [upload('a.txt')], uploadPath: '');
        final result = await done;

        expect(result.failed, 1);
        expect(result.firstError, quarkDisconnectedInline);
        expect(manager.isUploading, isFalse, reason: 'the UI unlocks');
      },
    );

    test('gives up on the batch after enough failures in a row', () async {
      var sent = 0;
      final manager = makeManager(
        concurrency: 1,
        maxAttempts: 1,
        maxConsecutiveFailures: 3,
        onSend: (currentPath, selectedFiles, serial, conflict) async {
          sent++;
          throw Exception('disk full');
        },
      );

      final done = manager.results.first;
      manager.enqueue(
        uploads: List.generate(50, (i) => upload('f$i.txt')),
        uploadPath: '',
      );
      final result = await done;

      expect(sent, 3, reason: 'it stopped rather than grinding through 50');
      expect(result.stoppedEarly, isTrue);
      expect(result.total, 50);
      expect(result.completed, 3);
      expect(result.skipped, 47);
      expect(result.firstError, "Couldn't upload f0.txt.");
      expect(manager.isUploading, isFalse);
    });

    test('a success resets the run of failures', () async {
      var sent = 0;
      final manager = makeManager(
        concurrency: 1,
        maxAttempts: 1,
        maxConsecutiveFailures: 3,
        onSend: (currentPath, selectedFiles, serial, conflict) async {
          sent++;
          // Fail, fail, succeed, repeating: intermittent, not terminal.
          if (sent % 3 != 0) throw Exception('flaky');
        },
      );

      final done = manager.results.first;
      manager.enqueue(
        uploads: List.generate(9, (i) => upload('f$i.txt')),
        uploadPath: '',
      );
      final result = await done;

      expect(result.stoppedEarly, isFalse, reason: 'never 3 bad in a row');
      expect(result.completed, 9);
      expect(result.failed, 6);
    });

    test('cancel stops the queue and unlocks', () async {
      final gates = <Completer<void>>[];
      final manager = makeManager(
        concurrency: 1,
        onSend: (currentPath, selectedFiles, serial, conflict) {
          final gate = Completer<void>();
          gates.add(gate);
          return gate.future;
        },
      );

      final done = manager.results.first;
      manager.enqueue(
        uploads: List.generate(20, (i) => upload('f$i.txt')),
        uploadPath: '',
      );
      await pumpEventQueue();

      manager.cancel();
      // The one in flight is not interrupted; it finishes and the run ends.
      for (final gate in List.of(gates)) {
        if (!gate.isCompleted) gate.complete();
      }
      final result = await done;

      expect(result.cancelled, isTrue);
      expect(result.completed, 1);
      expect(result.skipped, 19);
      expect(manager.isUploading, isFalse, reason: 'the UI unlocks');
    });

    test('cancel on an idle manager does nothing', () {
      final manager = makeManager(
        onSend: (currentPath, selectedFiles, serial, conflict) async {},
      );

      expect(manager.cancel, returnsNormally);
      expect(manager.isUploading, isFalse);
    });
  });

  /// A large file used to be read whole into the tab's memory and started again
  /// from zero on any interruption (#1629). Both are properties of what one
  /// worker does with one file; the pool above it is untouched.
  group('chunked uploads', () {
    late FakeResumableUploadClient server;
    late InMemoryUploadSessionStore store;
    late List<String> sentWhole;

    setUp(() {
      server = FakeResumableUploadClient();
      store = InMemoryUploadSessionStore();
      sentWhole = <String>[];
    });

    UploadManager managerFor({
      int chunkSizeBytes = 8,
      int chunkedThresholdBytes = 8,
      int concurrency = 1,
      int maxAttempts = kMaxUploadAttempts,
      int maxChunkAttempts = 3,
      int maxConsecutiveFailures = kMaxConsecutiveUploadFailures,
      Duration attemptTimeout = kUploadAttemptTimeout,
    }) => makeManager(
      onSend: (path, files, serial, conflict) async {
        sentWhole.add(files.single.filename!);
      },
      sessionClient: server,
      sessionStore: store,
      concurrency: concurrency,
      maxAttempts: maxAttempts,
      maxChunkAttempts: maxChunkAttempts,
      maxConsecutiveFailures: maxConsecutiveFailures,
      attemptTimeout: attemptTimeout,
      chunkSizeBytes: chunkSizeBytes,
      chunkedThresholdBytes: chunkedThresholdBytes,
    );

    final modified = DateTime.utc(2026, 2, 3);

    PendingUpload sized(String name, int size, {String relativeDir = ''}) {
      return PendingUpload(
        relativeDir: relativeDir,
        name: name,
        build: () async =>
            http.MultipartFile.fromBytes('files', _bytes, filename: name),
        openChunkSource: () async =>
            FakeUploadChunkSource(size, lastModified: modified),
      );
    }

    String keyFor(String name, int size, {String rootDir = ''}) {
      return uploadFileIdentity(
        rootDir: rootDir,
        fileName: name,
        size: size,
        lastModified: modified,
      );
    }

    Future<UploadBatchResult> enqueueChunked(
      UploadManager manager, {
      String name = 'big.bin',
      int size = 20,
      String uploadPath = '',
      String relativeDir = '',
    }) => runBatch(manager, [
      sized(name, size, relativeDir: relativeDir),
    ], uploadPath: uploadPath);

    String seedStoredSession({
      String fileName = 'big.bin',
      int size = 20,
      int? serverSize,
      String? serverName,
      int offset = 8,
      Duration age = Duration.zero,
      String? sessionId,
    }) {
      final id =
          sessionId ??
          server.seed(
            fileName: serverName ?? fileName,
            totalSize: serverSize ?? size,
            offset: offset,
          );
      store.write(
        UploadSessionRecord(
          fileKey: keyFor(fileName, size),
          sessionId: id,
          offset: offset,
          totalSize: size,
          fileName: fileName,
          createdAt: DateTime.now().subtract(age),
        ),
      );
      return id;
    }

    /// Every range the server was asked for, as `start-end` with an exclusive
    /// end — the form the client reasons in, before it becomes an inclusive
    /// Content-Range on the wire.
    void expectCovers(List<String> ranges, int total) {
      var expected = 0;
      for (final range in ranges) {
        final parts = range.split('-');
        expect(
          int.parse(parts[0]),
          expected,
          reason: 'chunk $range does not start where the last one ended',
        );
        expected = int.parse(parts[1]);
      }
      expect(expected, total, reason: 'the last chunk must reach the end');
    }

    test('a file below the threshold never opens a session', () async {
      // No regression in the common case: a photo is still one request, and
      // chunking it would only add a session round trip.
      final manager = managerFor(chunkedThresholdBytes: 16);

      final result = await enqueueChunked(
        manager,
        name: 'small.bin',
        size: 15,
        uploadPath: '/docs',
      );

      expect(sentWhole, ['small.bin']);
      expect(server.created, isEmpty);
      expect(server.ranges, isEmpty);
      expect(result.failed, 0);
    });

    test('a file with no chunk source takes the whole-file path', () async {
      // What keeps every pre-#1629 caller working.
      final manager = managerFor();

      final done = manager.results.first;
      manager.enqueue(
        uploads: [
          PendingUpload(
            relativeDir: '',
            name: 'legacy.bin',
            build: () async => http.MultipartFile.fromBytes(
              'files',
              _bytes,
              filename: 'legacy.bin',
            ),
          ),
        ],
        uploadPath: '',
      );
      final result = await done;

      expect(sentWhole, ['legacy.bin']);
      expect(server.created, isEmpty);
      expect(result.failed, 0);
    });

    test(
      'chunks a file that does not divide evenly by the chunk size',
      () async {
        // The last partial chunk is where off-by-one lives.
        final manager = managerFor();

        final result = await enqueueChunked(manager);

        expect(server.ranges, ['0-8', '8-16', '16-20']);
        expectCovers(server.ranges, 20);
        expect(
          sentWhole,
          isEmpty,
          reason: 'no multipart request for a big file',
        );
        expect(result.failed, 0);
        expect(result.succeeded, 1);
      },
    );

    test('a file that is exactly one chunk is one request', () async {
      final manager = managerFor();

      await enqueueChunked(manager, name: 'exact.bin', size: 8);

      expect(server.ranges, ['0-8']);
      expectCovers(server.ranges, 8);
    });

    test('a chunk that fails resumes from the committed offset', () async {
      // Not from zero: the offset the server has already accepted is the whole
      // point of the protocol.
      server.intercept = (attempt, start, end) async {
        if (attempt == 2) {
          throw Exception('connection reset');
        }
        return null;
      };
      final manager = managerFor();

      final result = await enqueueChunked(manager);

      expect(server.ranges, ['0-8', '8-16', '8-16', '16-20']);
      expect(
        server.ranges.where((r) => r == '0-8'),
        hasLength(1),
        reason: 'the bytes already committed are never sent again',
      );
      expect(server.created, hasLength(1), reason: 'the session survived');
      expect(result.failed, 0);
    });

    test('a 409 carrying the real offset resyncs and finishes', () async {
      // The lost-response case: the server has the bytes, the client does not
      // know it. Resyncing costs a header; restarting would cost the file.
      server.intercept = (attempt, start, end) async {
        if (attempt == 1) {
          server.sessions[server.created.last]!.offset = 8;
          return const ChunkOffsetMismatch(offset: 8);
        }
        return null;
      };
      final manager = managerFor();

      final result = await enqueueChunked(manager);

      expect(server.ranges, ['0-8', '8-16', '16-20']);
      expect(server.created, hasLength(1), reason: 'resync, not restart');
      expect(result.failed, 0);
    });

    test('resumes a stored session from where the server got to', () async {
      seedStoredSession();
      final key = keyFor('big.bin', 20);
      final manager = managerFor();

      final result = await enqueueChunked(manager);

      expect(server.created, isEmpty, reason: 'the stored session was reused');
      expect(server.ranges, ['8-16', '16-20']);
      expect(result.failed, 0);
      expect(store.read(key), isNull, reason: 'a finished file leaves nothing');
    });

    test(
      'a 404 on a resumed session discards the record and restarts',
      () async {
        seedStoredSession(sessionId: 'ghost');
        final key = keyFor('big.bin', 20);
        final manager = managerFor();

        final result = await enqueueChunked(manager);

        expect(
          server.created,
          hasLength(1),
          reason: 'a fresh session, not two',
        );
        expect(server.ranges, ['0-8', '8-16', '16-20']);
        expectCovers(server.ranges, 20);
        expect(result.failed, 0);
        expect(store.read(key), isNull);
      },
    );

    test('a stored record whose size disagrees is discarded', () async {
      // The identity is name, size and last-modified, which is weak on
      // purpose. This is the check that keeps the weakness from corrupting a
      // file: the server's own description of the session has to agree.
      final sessionId = seedStoredSession(serverSize: 999);
      final manager = managerFor();

      final result = await enqueueChunked(manager);

      expect(server.created, hasLength(1));
      expect(server.ranges, ['0-8', '8-16', '16-20']);
      expect(result.failed, 0);
      expect(server.deleted, [
        sessionId,
      ], reason: 'the session we abandoned frees its temp file now');
    });

    test('a stored record whose name disagrees is discarded', () async {
      seedStoredSession(serverName: 'other.bin');
      final manager = managerFor();

      await enqueueChunked(manager);

      expect(server.created, hasLength(1));
      expect(server.ranges, ['0-8', '8-16', '16-20']);
    });

    test(
      'a session that cannot be checked is deleted before starting over',
      () async {
        final sessionId = seedStoredSession();
        server.getSessionError = Exception('connection reset');
        final manager = managerFor();

        final result = await enqueueChunked(manager);

        expect(server.created, hasLength(1), reason: 'started over');
        expect(result.failed, 0);
        expect(server.deleted, [
          sessionId,
        ], reason: 'the session it replaced may still hold staged bytes');
      },
    );

    test('a stale record is pruned rather than resumed', () async {
      seedStoredSession(age: const Duration(days: 3));
      final manager = managerFor();

      await enqueueChunked(manager);

      expect(server.created, hasLength(1), reason: 'started over');
      expect(server.ranges, ['0-8', '8-16', '16-20']);
    });

    test('a session that vanishes mid-file starts that file over', () async {
      // Sessions live in the server's memory, so a restart drops them. The
      // client cannot resume what is not there.
      server.intercept = (attempt, start, end) async {
        if (attempt == 2) {
          return const ChunkSessionGone();
        }
        return null;
      };
      final manager = managerFor();

      final result = await enqueueChunked(manager);

      expect(server.created, hasLength(2), reason: 'a second session');
      expect(server.ranges, ['0-8', '8-16', '0-8', '8-16', '16-20']);
      expect(result.failed, 0);
      expect(store.read(keyFor('big.bin', 20)), isNull);
    });

    test('a session canceled from the Jobs page is not started over', () async {
      // #3972: the Jobs page cancels by deleting the session. Opening a new
      // one would quietly undo that.
      server.intercept = (attempt, start, end) async {
        if (attempt == 2) {
          final id = server.created.single;
          server.sessions.remove(id);
          server.canceled.add(id);
        }
        return null;
      };
      final manager = managerFor();

      final result = await enqueueChunked(manager);

      expect(server.created, hasLength(1), reason: 'no second session');
      expect(result.failed, 0, reason: 'a cancel is not a failure');
      expect(result.declined, 1);
      expect(store.read(keyFor('big.bin', 20)), isNull);
    });

    test('cancel stops a chunked file on a chunk boundary', () async {
      late UploadManager manager;
      server.intercept = (attempt, start, end) async {
        if (attempt == 1) {
          manager.cancel();
        }
        return null;
      };
      manager = managerFor();

      final result = await enqueueChunked(manager, size: 40);

      expect(server.ranges, ['0-8'], reason: 'it stopped at the boundary');
      expect(result.cancelled, isTrue);
      expect(result.completed, 0, reason: 'neither sent nor failed');
      expect(result.failed, 0);
      expect(
        server.deleted,
        server.created,
        reason: 'a canceled session frees its staged bytes now, not at expiry',
      );
      expect(store.read(keyFor('big.bin', 40)), isNull);
      expect(manager.isUploading, isFalse, reason: 'the UI unlocks');
    });

    test('giving up on a chunked file deletes its session', () async {
      server.intercept = (attempt, start, end) async {
        if (start == 8) {
          return const ChunkRejected(statusCode: 500, message: 'disk full');
        }
        return null;
      };
      final manager = managerFor(maxAttempts: 2);

      final result = await enqueueChunked(manager);

      expect(result.failed, 1);
      expect(server.created, hasLength(1), reason: 'the retry resumed it');
      expect(
        server.deleted,
        server.created,
        reason: 'nothing is left staged on the server once the client gives up',
      );
      expect(store.read(keyFor('big.bin', 20)), isNull);
    });

    test(
      'a resumed session holding every byte replays the last chunk to commit',
      () async {
        // A commit that failed (a full disk, say) leaves the session complete
        // but unwritten. Only a commit response means the file is in place.
        seedStoredSession(offset: 20);
        final key = keyFor('big.bin', 20);
        final manager = managerFor();

        final result = await enqueueChunked(manager);

        expect(server.created, isEmpty);
        expect(server.ranges, ['12-20'], reason: 'the final chunk, replayed');
        expect(server.sessions, isEmpty, reason: 'the replay committed it');
        expect(result.failed, 0);
        expect(store.read(key), isNull);
      },
    );

    test(
      'a replayed final chunk that still fails to commit is not a success',
      () async {
        final sessionId = seedStoredSession(offset: 20);
        final key = keyFor('big.bin', 20);
        server.intercept = (attempt, start, end) async =>
            const ChunkRejected(statusCode: 500, message: 'disk full');
        final manager = managerFor(maxAttempts: 1);

        final result = await enqueueChunked(manager);

        expect(server.ranges, ['12-20']);
        expect(result.failed, 1);
        expect(server.deleted, [sessionId]);
        expect(store.read(key), isNull);
      },
    );

    test('a rejected chunk fails the file, not the batch', () async {
      server.intercept = (attempt, start, end) async {
        if (start == 8) {
          return const ChunkRejected(statusCode: 400, message: 'bad range');
        }
        return null;
      };
      final manager = managerFor(maxAttempts: 1);

      final done = manager.results.first;
      manager.enqueue(
        uploads: [sized('big.bin', 20), sized('small.bin', 4)],
        uploadPath: '',
      );
      final result = await done;

      expect(result.failed, 1);
      expect(result.firstError, "Couldn't upload big.bin.");
      expect(sentWhole, ['small.bin'], reason: 'the other file still went');
    });

    test('gives up on the batch after enough chunked files fail', () async {
      server.intercept = (attempt, start, end) async =>
          const ChunkRejected(statusCode: 500, message: 'disk full');
      final manager = managerFor(maxAttempts: 1, maxConsecutiveFailures: 2);

      final done = manager.results.first;
      manager.enqueue(
        uploads: List.generate(6, (i) => sized('f$i.bin', 20)),
        uploadPath: '',
      );
      final result = await done;

      expect(result.stoppedEarly, isTrue);
      expect(result.failed, 2);
      expect(result.total, 6);
      expect(result.skipped, 4);
      expect(result.firstError, "Couldn't upload f0.bin.");
      expect(manager.isUploading, isFalse, reason: 'the UI unlocks');
    });

    test(
      'a chunk that never answers fails the file rather than the pool',
      () async {
        // The timeout bounds one chunk, not the whole file — a four-gigabyte
        // upload is minutes of honest work and must not trip it.
        server.intercept = (attempt, start, end) =>
            Completer<ChunkUploadOutcome?>().future;
        final manager = managerFor(
          maxAttempts: 1,
          maxChunkAttempts: 1,
          attemptTimeout: const Duration(milliseconds: 50),
        );

        final result = await enqueueChunked(manager);

        expect(result.failed, 1);
        expect(result.firstError, quarkDisconnectedInline);
        expect(manager.isUploading, isFalse);
      },
    );

    test('releases the chunk source however the file ends', () async {
      final sources = <FakeUploadChunkSource>[];
      server.intercept = (attempt, start, end) async =>
          const ChunkRejected(statusCode: 500, message: 'nope');
      final manager = makeManager(
        sessionClient: server,
        sessionStore: store,
        maxAttempts: 1,
      );

      await runBatch(manager, [
        PendingUpload(
          relativeDir: '',
          name: 'big.bin',
          build: () async => http.MultipartFile.fromBytes(
            'files',
            _bytes,
            filename: 'big.bin',
          ),
          openChunkSource: () async {
            final source = FakeUploadChunkSource(20);
            sources.add(source);
            return source;
          },
        ),
      ]);

      expect(sources.single.released, isTrue);
    });

    test('sends the session to the directory the file belongs in', () async {
      final manager = managerFor();

      await enqueueChunked(
        manager,
        name: 'a.mp4',
        relativeDir: 'photos/2024',
        uploadPath: '/vacation',
      );

      // Structure travels in rootDir, never in the filename (#1603).
      expect(server.createdRootDirs, ['vacation/photos/2024']);
      expect(server.createdFileNames, ['a.mp4']);
    });
  });
  group('a name the Quark already has', () {
    test('asks once and sends the answer with the file', () async {
      final conflicts = <UploadConflictChoice?>[];
      var refuse = true;
      final manager = makeManager(
        maxAttempts: 2,
        onSend: (currentPath, selectedFiles, serial, conflict) async {
          conflicts.add(conflict);
          if (conflict == null && refuse) {
            throw const ApiException(409, 'upload');
          }
        },
      );
      manager.conflictResolver = (fileName, {required offerApplyToAll}) async =>
          const UploadConflictAnswer(choice: UploadConflictChoice.keepBoth);

      manager.enqueue(uploads: [upload('a.txt')], uploadPath: '');
      final result = await manager.results.first;

      expect(conflicts, [null, UploadConflictChoice.keepBoth]);
      expect(result.succeeded, 1);
      expect(result.failed, 0);
      refuse = false;
    });

    test('a cancelled clash is not a failure', () async {
      final manager = makeManager(
        onSend: (currentPath, selectedFiles, serial, conflict) async {
          throw const ApiException(409, 'upload');
        },
      );
      manager.conflictResolver = (fileName, {required offerApplyToAll}) async =>
          const UploadConflictAnswer(choice: null);

      manager.enqueue(uploads: [upload('a.txt')], uploadPath: '');
      final result = await manager.results.first;

      expect(result.declined, 1);
      expect(result.failed, 0);
      expect(result.succeeded, 0);
    });

    test(
      'an answer that stands is asked for once and used for the rest',
      () async {
        var asked = 0;
        final manager = makeManager(
          concurrency: 1,
          onSend: (currentPath, selectedFiles, serial, conflict) async {
            if (conflict == null) {
              throw const ApiException(409, 'upload');
            }
          },
        );
        manager.conflictResolver =
            (fileName, {required offerApplyToAll}) async {
              asked++;
              expect(offerApplyToAll, isTrue);
              return const UploadConflictAnswer(
                choice: UploadConflictChoice.replace,
                applyToAll: true,
              );
            };

        manager.enqueue(
          uploads: [upload('a.txt'), upload('b.txt'), upload('c.txt')],
          uploadPath: '',
        );
        final result = await manager.results.first;

        expect(asked, 1);
        expect(result.succeeded, 3);
      },
    );

    test('with nobody to ask, the file is reported as failed', () async {
      final manager = makeManager(
        onSend: (currentPath, selectedFiles, serial, conflict) async {
          throw const ApiException(409, 'upload');
        },
      );

      manager.enqueue(uploads: [upload('a.txt')], uploadPath: '');
      final result = await manager.results.first;

      expect(result.failed, 1);
      expect(result.firstError, Errors.fileNameTaken);
    });

    test('a chunked upload asks too, and reopens its session', () async {
      final server = FakeResumableUploadClient()..refuseUntilAnswered = true;
      final manager = makeManager(
        sessionClient: server,
        sessionStore: InMemoryUploadSessionStore(),
      );
      manager.conflictResolver = (fileName, {required offerApplyToAll}) async =>
          const UploadConflictAnswer(choice: UploadConflictChoice.keepBoth);

      final result = await runBatch(manager, [
        PendingUpload(
          relativeDir: '',
          name: 'big.bin',
          build: () async => http.MultipartFile.fromBytes(
            'files',
            _bytes,
            filename: 'big.bin',
          ),
          openChunkSource: () async => FakeUploadChunkSource(20),
        ),
      ]);

      expect(server.createdConflicts, [null, UploadConflictChoice.keepBoth]);
      expect(result.succeeded, 1);
    });
  });

  group('client-rendered thumbnails (#2379)', () {
    final thumbnail = Uint8List.fromList([9, 8]);

    PendingUpload rendered(
      String name, {
      int? size,
      required Future<Uint8List?> Function() render,
      Future<Uint8List?> Function()? renderPreview,
    }) {
      return PendingUpload(
        relativeDir: '',
        name: name,
        build: () async =>
            http.MultipartFile.fromBytes('files', _bytes, filename: name),
        openChunkSource: size == null
            ? null
            : () async => FakeUploadChunkSource(size),
        renderThumbnail: render,
        renderPreview: renderPreview,
      );
    }

    test('a whole upload carries the thumbnail after its file', () async {
      final sent = <List<String>>[];
      final manager = makeManager(
        onSend: (currentPath, selectedFiles, serial, conflict) async {
          sent.add([for (final f in selectedFiles) '${f.field}:${f.filename}']);
        },
      );

      final done = manager.results.first;
      manager.enqueue(
        uploads: [rendered('clip.mov', render: () async => thumbnail)],
        uploadPath: '',
      );
      await done;

      expect(sent, [
        ['files:clip.mov', 'thumbnail:clip.mov'],
      ]);
    });

    test('a whole upload carries the preview after its thumbnail', () async {
      final sent = <List<String>>[];
      final manager = makeManager(
        onSend: (currentPath, selectedFiles, serial, conflict) async {
          sent.add([for (final f in selectedFiles) '${f.field}:${f.filename}']);
        },
      );

      final done = manager.results.first;
      manager.enqueue(
        uploads: [
          rendered(
            'a.heic',
            render: () async => thumbnail,
            renderPreview: () async => thumbnail,
          ),
          rendered(
            'b.heic',
            render: () async => null,
            renderPreview: () async => thumbnail,
          ),
        ],
        uploadPath: '',
      );
      await done;

      expect(sent, [
        ['files:a.heic', 'thumbnail:a.heic', 'preview:a.heic'],
        ['files:b.heic', 'preview:b.heic'],
      ]);
    });

    // #3533: the file landed and the request broke in its thumbnail. Sending
    // the file again would land a second copy of it.
    test(
      'a file that landed before its thumbnail broke is not sent again',
      () async {
        final sent = <List<String>>[];
        final manager = makeManager(
          onSend: (currentPath, selectedFiles, serial, conflict) async {
            sent.add([
              for (final f in selectedFiles) '${f.field}:${f.filename}',
            ]);
            throw const UploadBatchFailure(400, ['clip.mov']);
          },
        );

        final done = manager.results.first;
        manager.enqueue(
          uploads: [rendered('clip.mov', render: () async => thumbnail)],
          uploadPath: '',
        );
        final result = await done;

        expect(sent, [
          ['files:clip.mov', 'thumbnail:clip.mov'],
        ]);
        expect((result.succeeded, result.failed), (1, 0));
      },
    );

    test('renders once however many attempts the file takes', () async {
      var renders = 0;
      var attempts = 0;
      final manager = makeManager(
        onSend: (currentPath, selectedFiles, serial, conflict) async {
          if (++attempts == 1) throw Exception('connection reset');
        },
      );

      final done = manager.results.first;
      manager.enqueue(
        uploads: [
          rendered(
            'clip.mov',
            render: () async {
              renders++;
              return thumbnail;
            },
          ),
        ],
        uploadPath: '',
      );
      final result = await done;

      expect(result.failed, 0);
      expect(attempts, 2);
      expect(renders, 1);
    });

    test('a render that fails sends the file alone', () async {
      final sent = <List<String>>[];
      final manager = makeManager(
        onSend: (currentPath, selectedFiles, serial, conflict) async {
          sent.add([for (final f in selectedFiles) f.field]);
        },
      );

      final done = manager.results.first;
      manager.enqueue(
        uploads: [
          rendered('a.heic', render: () async => throw Exception('no codec')),
          rendered('b.heic', render: () async => null),
        ],
        uploadPath: '',
      );
      final result = await done;

      expect(result.failed, 0);
      expect(sent, [
        ['files'],
        ['files'],
      ]);
    });

    test('a chunked upload attaches them where the file landed', () async {
      final server = FakeResumableUploadClient();
      final attached = <String>[];
      final manager = makeManager(
        sessionClient: server,
        sessionStore: InMemoryUploadSessionStore(),
        thumbnailSender: ({required path, serial, thumbnail, preview}) async {
          attached.add('$serial:$path:${thumbnail?.length}:${preview?.length}');
        },
      );

      final result = await runBatch(
        manager,
        [
          rendered(
            'big.mov',
            size: 20,
            render: () async => thumbnail,
            renderPreview: () async => Uint8List(5),
          ),
        ],
        uploadPath: '/clips',
        serial: 'usb',
      );

      expect(result.failed, 0);
      expect(attached, ['usb:clips/big.mov:2:5']);
    });

    test('a chunked file still counts as sent when attaching fails', () async {
      final manager = makeManager(
        sessionClient: FakeResumableUploadClient(),
        sessionStore: InMemoryUploadSessionStore(),
        thumbnailSender: ({required path, serial, thumbnail, preview}) async =>
            throw const ApiException(500, 'upload the thumbnail'),
      );

      final result = await runBatch(manager, [
        rendered('big.mov', size: 20, render: () async => thumbnail),
      ]);

      expect(result.failed, 0);
      expect(result.succeeded, 1);
    });
  });
}

final _bytes = Uint8List.fromList([1, 2, 3]);
