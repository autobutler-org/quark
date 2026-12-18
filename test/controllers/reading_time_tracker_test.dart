import 'dart:ui' show AppLifecycleState;

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/reading_time_tracker.dart';
import 'package:quark/models/reading_stats.dart';
import 'package:quark/utils/book_reader_config.dart';
import 'package:quark/utils/error_text.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef _RecordedCall = ({
  String relPath,
  String? serial,
  String day,
  int seconds,
  String title,
});

/// Active reading time tracker (#4918): idle cutoff after 2 minutes, paused
/// while the app is in the background, batching, local retry after failed send,
/// and sending nothing when reading history is off.
void main() {
  late DateTime clock;
  late bool historyEnabled;
  late Object? sendError;
  late bool serverRecorded;
  late List<_RecordedCall> sent;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    clock = DateTime(2026, 12, 16, 10, 0, 0);
    historyEnabled = true;
    sendError = null;
    serverRecorded = true;
    sent = [];
  });

  ReadingTimeTracker makeTracker({
    String relPath = 'books/dune.epub',
    String? serial,
    String title = 'Dune',
    Duration batchInterval = Duration.zero,
    int maxBatchSeconds = BookReaderConfig.readingTimeMaxBatchSeconds,
    bool persistPending = true,
  }) => ReadingTimeTracker(
    relPath: relPath,
    serial: serial,
    title: () => title,
    now: () => clock,
    batchInterval: batchInterval,
    maxBatchSeconds: maxBatchSeconds,
    persistPending: persistPending,
    loadHistoryEnabled: () async => historyEnabled,
    recordTime:
        (relPath, {serial, required day, required seconds, title = ''}) async {
          final err = sendError;
          if (err != null) throw err;
          sent.add((
            relPath: relPath,
            serial: serial,
            day: day,
            seconds: seconds,
            title: title,
          ));
          return RecordedReadingTime(
            day: day,
            deviceSerial: serial ?? '',
            relPath: relPath,
            title: title,
            addedSeconds: serverRecorded ? seconds : 0,
            bookSeconds: serverRecorded ? seconds : 0,
            daySeconds: serverRecorded ? seconds : 0,
            recorded: serverRecorded,
          );
        },
  );

  test('does not count idle time past the 2-minute cutoff', () async {
    final tracker = makeTracker();
    await tracker.start();

    // Active for 45s, then idle for 5 minutes without scrolling.
    clock = clock.add(const Duration(seconds: 45));
    await tracker.flush();
    expect(sent, hasLength(1));
    expect(sent.single.seconds, 45);

    clock = clock.add(const Duration(minutes: 5));
    await tracker.flush();
    // Only the remaining 75s up to the 2-minute cutoff should count (45 + 75 = 120).
    expect(sent, hasLength(2));
    expect(sent.last.seconds, 75);

    // Further idle time counts 0 seconds and sends nothing.
    clock = clock.add(const Duration(minutes: 10));
    await tracker.flush();
    expect(sent, hasLength(2));

    // A scroll/page turn resumes active counting.
    tracker.recordActivity();
    clock = clock.add(const Duration(seconds: 30));
    await tracker.dispose();
    expect(sent, hasLength(3));
    expect(sent.last.seconds, 30);
  });

  test(
    'stops counting and flushes immediately when app moves to the background',
    () async {
      final tracker = makeTracker();
      await tracker.start();

      clock = clock.add(const Duration(seconds: 40));
      tracker.setLifecycleState(AppLifecycleState.paused);
      await pumpEventQueue();
      expect(sent, hasLength(1));
      expect(sent.single.seconds, 40);

      // Time spent in the background is never counted, even inside 2 minutes.
      clock = clock.add(const Duration(seconds: 90));
      await tracker.flush();
      expect(sent, hasLength(1));

      // Returning to foreground resumes counting from the resume moment only.
      tracker.setLifecycleState(AppLifecycleState.resumed);
      clock = clock.add(const Duration(seconds: 25));
      await tracker.dispose();
      expect(sent, hasLength(2));
      expect(sent.last.seconds, 25);
    },
  );

  test('batches active reading time and respects maxBatchSeconds', () async {
    final tracker = makeTracker(maxBatchSeconds: 60);
    await tracker.start();

    // Keep scrolling every minute for 2m30s without flushing, then flush once.
    for (var i = 0; i < 2; i++) {
      clock = clock.add(const Duration(seconds: 60));
      tracker.recordActivity();
    }
    clock = clock.add(const Duration(seconds: 30));
    await tracker.flush();

    expect([for (final c in sent) c.seconds], [60, 60, 30]);
    expect(sent.first.day, '2026-12-16');
    expect(sent.first.title, 'Dune');
    await tracker.dispose();
  });

  test('splits active reading time across local midnight', () async {
    clock = DateTime(2026, 12, 16, 23, 59, 40);
    final tracker = makeTracker();
    await tracker.start();

    clock = DateTime(2026, 12, 17, 0, 0, 35);
    await tracker.flush();

    expect(sent, hasLength(2));
    expect(sent[0].day, '2026-12-16');
    expect(sent[0].seconds, 20);
    expect(sent[1].day, '2026-12-17');
    expect(sent[1].seconds, 35);
    await tracker.dispose();
  });

  test('keeps failed batches locally and retries on the next flush', () async {
    final tracker = makeTracker();
    await tracker.start();

    sendError = const ApiException(503);
    clock = clock.add(const Duration(seconds: 50));
    await tracker.flush();
    expect(sent, isEmpty);
    expect(tracker.pendingSeconds, 50);

    // Additional active reading accumulates into the queued batch.
    tracker.recordActivity();
    clock = clock.add(const Duration(seconds: 30));
    sendError = null;
    await tracker.flush();

    expect(sent, hasLength(1));
    expect(sent.single.seconds, 80);
    expect(tracker.pendingSeconds, 0);
    await tracker.dispose();
  });

  test(
    'persists a failed batch across sessions and retries when reopened',
    () async {
      final first = makeTracker();
      await first.start();

      sendError = const ApiException(503);
      clock = clock.add(const Duration(seconds: 45));
      await first.dispose();
      expect(sent, isEmpty);

      // A later session picks up the persisted batch and delivers it once online.
      sendError = null;
      final second = makeTracker();
      await second.start();
      await pumpEventQueue();

      expect(sent, hasLength(1));
      expect(sent.single.seconds, 45);
      expect(second.pendingSeconds, 0);
      await second.dispose();
    },
  );

  test('sends nothing at all when Keep my reading history is off', () async {
    historyEnabled = false;
    final tracker = makeTracker();
    await tracker.start();

    clock = clock.add(const Duration(seconds: 60));
    tracker.recordActivity();
    clock = clock.add(const Duration(seconds: 60));
    tracker.setLifecycleState(AppLifecycleState.paused);
    await tracker.flush();
    await tracker.dispose();

    expect(sent, isEmpty);
    expect(tracker.pendingSeconds, 0);
  });

  test('stops sending if the server replies recorded=false', () async {
    serverRecorded = false;
    final tracker = makeTracker();
    await tracker.start();

    clock = clock.add(const Duration(seconds: 40));
    await tracker.flush();
    expect(sent, hasLength(1));
    expect(tracker.historyEnabled, isFalse);

    tracker.recordActivity();
    clock = clock.add(const Duration(seconds: 40));
    await tracker.flush();
    await tracker.dispose();
    expect(sent, hasLength(1));
  });

  testWidgets('flushes periodically while reading in the foreground', (
    tester,
  ) async {
    final tracker = makeTracker(
      batchInterval: BookReaderConfig.readingTimeBatchInterval,
      persistPending: false,
    );
    await tracker.start();

    clock = clock.add(BookReaderConfig.readingTimeBatchInterval);
    await tester.pump(BookReaderConfig.readingTimeBatchInterval);

    expect(sent, hasLength(1));
    expect(
      sent.single.seconds,
      BookReaderConfig.readingTimeBatchInterval.inSeconds,
    );
    await tracker.dispose();
  });
}
