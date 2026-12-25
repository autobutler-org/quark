// cspell:ignore Moby Loomings

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart'
    show
        DeviceOrientation,
        KeyDownEvent,
        KeyRepeatEvent,
        KeyUpEvent,
        LogicalKeyboardKey,
        PhysicalKeyboardKey;
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/book_reader_controller.dart';
import 'package:quark/controllers/reading_time_tracker.dart';
import 'package:material_ui/material_ui.dart' show Color, FontWeight, TimeOfDay;
import 'package:quark/models/book.dart';
import 'package:quark/models/book_manifest.dart';
import 'package:quark/models/book_search_page.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/local_reading_place.dart';
import 'package:quark/models/reader_settings.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/models/reading_stats.dart';
import 'package:quark/utils/book_reader_config.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/reader_config.dart';
import 'package:quark/utils/reading_pace_estimator.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark/models/reading_annotation.dart';
import 'package:quark/utils/book_annotation_anchoring.dart';

List<QuarkDocumentBlock> _blocks(int count) => [
  for (var i = 0; i < count; i++)
    QuarkDocumentParagraph(
      runs: [QuarkDocumentRun(text: 'Paragraph $i')],
      characters: 11,
    ),
];

/// The reader's state with fake services (#4842, #4849): opening at the saved
/// place, chapters fetched on demand and released, debounced/background/close
/// saving, local cache & offline retry, newer-timestamp reconciliation, and
/// other-device resume notice with Go back.
void main() {
  const manifest = BookManifest(
    title: 'Treasure Island',
    chapterSizes: [100, 300, 600, 0, 0, 0, 0, 0, 0, 0, 0, 0],
  );

  late List<int> fetched;
  late List<({String locator, double progress, String? deviceName})> saved;
  late Object? manifestError;
  late Object? stateError;
  late Object? saveError;
  late ReadingState state;
  late List<Book> library;
  late int listed;
  late List<String> fontLoads;
  late List<({Book book, bool finished})> finishedCalls;
  late Object? finishError;
  late LocalReadingPlace? localPlace;
  late bool localDeleted;
  late String thisDeviceName;
  late DateTime clock;
  late StreamController<void> reachable;

  setUp(() {
    library = [];
    listed = 0;
    fontLoads = [];
    finishedCalls = [];
    finishError = null;
    fetched = [];
    saved = [];
    manifestError = null;
    stateError = null;
    saveError = null;
    state = const ReadingState();
    localPlace = null;
    localDeleted = false;
    thisDeviceName = 'Pixel 8';
    clock = DateTime.utc(2026, 12, 16, 12, 0, 0);
    reachable = StreamController<void>.broadcast();
  });

  tearDown(() async {
    await reachable.close();
  });

  BookReaderController controller({
    BookManifest book = manifest,
    Duration saveDelay = BookReaderConfig.saveDelay,
    Duration retryBase = BookReaderConfig.saveRetryBase,
    Duration retryCap = BookReaderConfig.saveRetryCap,
  }) => BookReaderController(
    path: 'books/treasure-island.epub',
    saveDelay: saveDelay,
    retryBase: retryBase,
    retryCap: retryCap,
    now: () => clock,
    onReachable: reachable.stream,
    loadDeviceName: () async => thisDeviceName,
    loadDeviceId: () async => 'device-pixel-8',
    loadLocalPlace: (relPath, {serial}) async => localPlace,
    saveLocalPlace: (relPath, place, {serial}) async => localPlace = place,
    deleteLocalPlace: (relPath, {serial}) async {
      localPlace = null;
      localDeleted = true;
    },
    loadManifest: (path, {serial}) async {
      if (manifestError case final error?) throw error;
      return book;
    },
    loadChapter: (path, index, {serial}) async {
      fetched.add(index);
      return _blocks(10);
    },
    loadReadingState: (relPath, {serial}) async {
      if (stateError case final error?) throw error;
      return state;
    },
    saveReadingState:
        (
          relPath, {
          serial,
          required locator,
          required progress,
          deviceName,
        }) async {
          if (saveError case final error?) throw error;
          saved.add((
            locator: locator,
            progress: progress,
            deviceName: deviceName,
          ));
          return ReadingState(
            locator: locator,
            progress: progress,
            deviceName: deviceName ?? '',
            updatedAt: clock,
          );
        },
    listBooks: (sort, filters) async {
      listed++;
      return library;
    },
    loadFont: (font, {regularOnly = false}) async =>
        fontLoads.add('${font.name}${regularOnly ? ' regular' : ''}'),
    setFinished: (book, {required finished}) async {
      if (finishError case final error?) throw error;
      finishedCalls.add((book: book, finished: finished));
    },
  );

  test('opens at the saved place, with the book\'s title', () async {
    state = ReadingState(
      locator: ReadingState.encodeBookLocator(
        const BookLocator(chapter: 2, block: 5, offset: 3),
      ),
    );
    final reader = controller();
    addTearDown(reader.dispose);
    await reader.load();

    expect(reader.isLoading, isFalse);
    expect(reader.error, isNull);
    expect(reader.title, 'Treasure Island');
    expect(reader.chapterCount, 12);
    expect(
      reader.startLocator,
      const BookLocator(chapter: 2, block: 5, offset: 3),
    );
    expect(reader.resumeNotice, isNull);
  });

  test('a book never opened, or a place it cannot read, starts at the '
      'beginning', () async {
    for (final locator in ['', 'page=4', '{"chapter":99}', '{"chapter":-1}']) {
      localPlace = null;
      state = ReadingState(locator: locator);
      final reader = controller();
      await reader.load();
      expect(reader.startLocator, isNull, reason: locator);
      expect(reader.error, isNull, reason: locator);
      reader.dispose();
    }

    localPlace = null;
    stateError = const ApiException(500);
    final reader = controller();
    addTearDown(reader.dispose);
    await reader.load();
    expect(reader.error, isNull, reason: 'the book still opens');
    expect(reader.startLocator, isNull);
  });

  test('a failed open holds the error, and load retries', () async {
    manifestError = const ApiException(500);
    final reader = controller();
    addTearDown(reader.dispose);
    await reader.load();
    expect(reader.error, isA<ApiException>());
    expect(reader.isLoading, isFalse);

    manifestError = null;
    await reader.load();
    expect(reader.error, isNull);
    expect(reader.chapterCount, 12);
  });

  test('a protected book opens with its refusal', () async {
    final reader = controller(
      book: const BookManifest(
        title: '',
        chapterSizes: [1],
        unreadable: BookRefusalCode.protected,
      ),
    );
    addTearDown(reader.dispose);
    await reader.load();
    expect(reader.refusal, BookRefusalCode.protected);
    expect(reader.title, 'treasure-island', reason: 'the file name stands in');
  });

  test('a book the Quark will not open at all is a refusal too', () async {
    manifestError = const BookRefusal(BookRefusalCode.malformed);
    final reader = controller();
    addTearDown(reader.dispose);
    await reader.load();
    expect(reader.refusal, BookRefusalCode.malformed);
  });

  test('fetches the chapters the view needs once each, and releases the '
      'least recently needed past the cache', () async {
    final reader = controller();
    addTearDown(reader.dispose);
    await reader.load();

    reader.keepChapters(0, 1);
    reader.keepChapters(0, 1);
    await pumpEventQueue();
    expect(fetched, [0, 1]);
    expect(reader.blocksOf(0), hasLength(10));

    // Walk through the book a chapter at a time.
    for (var first = 1; first < 11; first++) {
      reader.keepChapters(first, first + 1);
      await pumpEventQueue();
    }
    final loaded = [
      for (var i = 0; i < 12; i++)
        if (reader.blocksOf(i) != null) i,
    ];
    expect(loaded, hasLength(2 + BookReaderConfig.keptChapters));
    expect(loaded, containsAll([10, 11]));
    expect(loaded, isNot(contains(0)), reason: 'the first went first');
  });

  test('a chapter that fails holds its error until retried', () async {
    var fail = true;
    final reader = BookReaderController(
      path: 'b.epub',
      onReachable: reachable.stream,
      loadLocalPlace: (relPath, {serial}) async => null,
      saveLocalPlace: (relPath, place, {serial}) async {},
      loadDeviceName: () async => 'Pixel 8',
      loadDeviceId: () async => 'dev-1',
      loadManifest: (path, {serial}) async => manifest,
      loadChapter: (path, index, {serial}) async {
        if (fail) throw const ApiException(500);
        return _blocks(2);
      },
      loadReadingState: (relPath, {serial}) async => const ReadingState(),
    );
    addTearDown(reader.dispose);
    await reader.load();
    reader.keepChapters(0, 0);
    await pumpEventQueue();
    expect(reader.chapterError(0), isA<ApiException>());

    reader.keepChapters(0, 0);
    await pumpEventQueue();
    expect(reader.chapterError(0), isNotNull, reason: 'no retry by itself');

    fail = false;
    reader.retryChapter(0);
    await pumpEventQueue();
    expect(reader.chapterError(0), isNull);
    expect(reader.blocksOf(0), hasLength(2));
  });

  test('progress is measured in chapter sizes', () async {
    final reader = controller();
    addTearDown(reader.dispose);
    await reader.load();
    reader.keepChapters(1, 1);
    await pumpEventQueue();

    expect(reader.progressAt(const BookLocator(chapter: 0)), 0);
    // Chapter 0 (100) and half of chapter 1 (150) of 1000.
    expect(reader.progressAt(const BookLocator(chapter: 1, block: 5)), 0.25);
  });

  testWidgets('saves the place once the reader rests, not on every move', (
    tester,
  ) async {
    final reader = controller();
    addTearDown(reader.dispose);
    await reader.load();

    reader.savePosition(const BookLocator(chapter: 1, block: 1));
    await tester.pump(const Duration(seconds: 1));
    reader.savePosition(const BookLocator(chapter: 1, block: 2));
    await tester.pump(const Duration(seconds: 1));
    expect(saved, isEmpty);
    expect(
      localPlace?.bookLocator,
      const BookLocator(chapter: 1, block: 2),
      reason: 'local cache updates immediately before debounce completes',
    );
    expect(localPlace?.pendingSync, isTrue);

    await tester.pump(BookReaderConfig.saveDelay);
    expect(saved, hasLength(1));
    expect(
      ReadingState(locator: saved.single.locator).bookLocator,
      const BookLocator(chapter: 1, block: 2),
    );
    expect(saved.single.progress, inInclusiveRange(0, 1));
    expect(saved.single.deviceName, 'Pixel 8');
    expect(localPlace?.pendingSync, isFalse);
  });

  test('closing the book saves a place still waiting, and the place it '
      'opened on is not saved again', () async {
    const start = BookLocator(chapter: 2, block: 5);
    state = ReadingState(locator: ReadingState.encodeBookLocator(start));
    final reader = controller();
    await reader.load();

    reader.savePosition(start);
    await reader.flush();
    expect(saved, isEmpty);

    reader.savePosition(const BookLocator(chapter: 2, block: 6));
    reader.dispose();
    await pumpEventQueue();
    expect(saved, hasLength(1));
    expect(saved.single.deviceName, 'Pixel 8');
  });

  group('resume and sync (#4849)', () {
    test(
      'moving to the background flushes a pending save without duplicating',
      () async {
        final reader = controller();
        addTearDown(reader.dispose);
        await reader.load();

        reader.savePosition(const BookLocator(chapter: 1, block: 4));
        expect(saved, isEmpty);

        reader.onAppLifecycleStateChanged(AppLifecycleState.inactive);
        reader.onAppLifecycleStateChanged(AppLifecycleState.hidden);
        reader.onAppLifecycleStateChanged(AppLifecycleState.paused);
        await pumpEventQueue();

        expect(saved, hasLength(1));
        expect(
          ReadingState(locator: saved.single.locator).bookLocator,
          const BookLocator(chapter: 1, block: 4),
        );

        // Detached also flushes a newly moved place.
        reader.savePosition(const BookLocator(chapter: 1, block: 5));
        reader.onAppLifecycleStateChanged(AppLifecycleState.detached);
        await pumpEventQueue();
        expect(saved, hasLength(2));
      },
    );

    testWidgets(
      'failed save keeps pending local cache and retries on backoff timer',
      (tester) async {
        saveError = const ApiException(503);
        final reader = controller();
        addTearDown(reader.dispose);
        await reader.load();

        reader.savePosition(const BookLocator(chapter: 2, block: 3));
        await tester.pump(BookReaderConfig.saveDelay);
        expect(saved, isEmpty);
        expect(reader.hasPendingSync, isTrue);
        expect(localPlace?.pendingSync, isTrue);
        expect(
          localPlace?.bookLocator,
          const BookLocator(chapter: 2, block: 3),
        );

        // First retry after saveRetryBase still fails -> schedules doubled backoff.
        await tester.pump(BookReaderConfig.saveRetryBase);
        expect(saved, isEmpty);
        expect(reader.hasPendingSync, isTrue);

        // Server recovers before second retry (2 * saveRetryBase).
        saveError = null;
        await tester.pump(BookReaderConfig.saveRetryBase * 2);
        expect(saved, hasLength(1));
        expect(reader.hasPendingSync, isFalse);
        expect(localPlace?.pendingSync, isFalse);
        expect(
          ReadingState(locator: saved.single.locator).bookLocator,
          const BookLocator(chapter: 2, block: 3),
        );
      },
    );

    testWidgets(
      'failed save retries immediately when the Quark becomes reachable',
      (tester) async {
        saveError = const ApiException(503);
        final reader = controller();
        addTearDown(reader.dispose);
        await reader.load();

        reader.savePosition(const BookLocator(chapter: 2, block: 7));
        await tester.pump(BookReaderConfig.saveDelay);
        expect(saved, isEmpty);
        expect(reader.hasPendingSync, isTrue);

        // Quark becomes reachable well before retry timer expires.
        saveError = null;
        reachable.add(null);
        await tester.pump();

        expect(saved, hasLength(1));
        expect(reader.hasPendingSync, isFalse);
        expect(localPlace?.pendingSync, isFalse);
      },
    );

    test(
      'opens cleanly from local cache when server state is unreachable',
      () async {
        stateError = const ApiException(503);
        localPlace = LocalReadingPlace(
          locator: ReadingState.encodeBookLocator(
            const BookLocator(chapter: 3, block: 2),
          ),
          progress: 0.4,
          updatedAt: DateTime.utc(2026, 12, 16, 11, 0),
          deviceId: 'device-pixel-8',
          deviceName: 'Pixel 8',
          pendingSync: true,
        );

        final reader = controller();
        addTearDown(reader.dispose);
        await reader.load();

        expect(reader.error, isNull);
        expect(reader.startLocator, const BookLocator(chapter: 3, block: 2));
        expect(reader.resumeNotice, isNull);
        expect(reader.hasPendingSync, isTrue);

        // Once reachable, the pending local place pushes automatically.
        reachable.add(null);
        await pumpEventQueue();
        expect(saved, hasLength(1));
        expect(
          ReadingState(locator: saved.single.locator).bookLocator,
          const BookLocator(chapter: 3, block: 2),
        );
        expect(reader.hasPendingSync, isFalse);
      },
    );

    test('newer timestamp wins: local newer opens locally and pushes to '
        'server', () async {
      state = ReadingState(
        locator: ReadingState.encodeBookLocator(
          const BookLocator(chapter: 1, block: 1),
        ),
        progress: 0.15,
        deviceName: "Dana's iPad",
        updatedAt: DateTime.utc(2026, 12, 16, 10, 0),
      );
      localPlace = LocalReadingPlace(
        locator: ReadingState.encodeBookLocator(
          const BookLocator(chapter: 2, block: 4),
        ),
        progress: 0.45,
        updatedAt: DateTime.utc(2026, 12, 16, 11, 30),
        deviceId: 'device-pixel-8',
        deviceName: 'Pixel 8',
        pendingSync: true,
      );

      final reader = controller();
      addTearDown(reader.dispose);
      await reader.load();
      await pumpEventQueue();

      expect(reader.startLocator, const BookLocator(chapter: 2, block: 4));
      expect(reader.resumeNotice, isNull);
      expect(saved, hasLength(1));
      expect(
        ReadingState(locator: saved.single.locator).bookLocator,
        const BookLocator(chapter: 2, block: 4),
      );
      expect(saved.single.progress, 0.45);
      expect(localPlace?.pendingSync, isFalse);
    });

    test('newer timestamp wins: server newer from another device opens there '
        'with notice and Go back restores this device\'s place', () async {
      const localLoc = BookLocator(chapter: 1, block: 2);
      const remoteLoc = BookLocator(chapter: 3, block: 5);

      localPlace = LocalReadingPlace(
        locator: ReadingState.encodeBookLocator(localLoc),
        progress: 0.2,
        updatedAt: DateTime.utc(2026, 12, 16, 9, 0),
        deviceId: 'device-pixel-8',
        deviceName: 'Pixel 8',
      );
      state = ReadingState(
        locator: ReadingState.encodeBookLocator(remoteLoc),
        progress: 0.6,
        deviceName: "Dana's iPad",
        updatedAt: DateTime.utc(2026, 12, 16, 11, 0),
      );

      final reader = controller();
      addTearDown(reader.dispose);
      await reader.load();

      expect(reader.startLocator, remoteLoc);
      expect(reader.resumeNotice, isNotNull);
      expect(
        reader.resumeNotice!.message,
        "Picked up where you left off on Dana's iPad",
      );
      expect(reader.resumeNotice!.previousLocator, localLoc);

      final target = reader.goBackToPreviousPlace();
      expect(target, localLoc);
      expect(reader.resumeNotice, isNull);
      expect(localPlace?.bookLocator, localLoc);
      expect(localPlace?.pendingSync, isTrue);

      await reader.flush();
      expect(saved, hasLength(1));
      expect(ReadingState(locator: saved.single.locator).bookLocator, localLoc);
      expect(saved.single.deviceName, 'Pixel 8');
    });

    test('a place KOReader left opens at the chapter and block that far '
        'through, with the notice and the way back', () async {
      const localLoc = BookLocator(chapter: 1, block: 2);
      localPlace = LocalReadingPlace(
        locator: ReadingState.encodeBookLocator(localLoc),
        progress: 0.2,
        updatedAt: DateTime.utc(2026, 12, 16, 9, 0),
        deviceId: 'device-pixel-8',
        deviceName: 'Pixel 8',
      );
      // 0.75 of [100, 300, 600] is over half way through the third chapter.
      state = ReadingState(
        locator: '{"progress":0.75}',
        progress: 0.75,
        deviceName: 'Paperwhite',
        updatedAt: DateTime.utc(2026, 12, 16, 11, 0),
      );

      final reader = controller();
      addTearDown(reader.dispose);
      await reader.load();

      const resolved = BookLocator(chapter: 2, block: 5);
      expect(reader.startLocator, resolved);
      expect(
        reader.resumeNotice?.message,
        'Picked up where you left off on Paperwhite',
      );
      expect(reader.resumeNotice!.previousLocator, localLoc);
      await pumpEventQueue();
      expect(localPlace?.bookLocator, resolved);
      expect(localPlace?.pendingSync, isFalse);
      expect(saved, isEmpty, reason: 'opening must not overwrite the place');

      expect(reader.goBackToPreviousPlace(), localLoc);
    });

    test('a place KOReader left opens there on a device that has never read '
        'the book, and again on the next open without a notice', () async {
      state = ReadingState(
        locator: '{"progress":0.39,"chapterHint":2}',
        progress: 0.39,
        deviceName: 'Paperwhite',
        updatedAt: DateTime.utc(2026, 12, 16, 11, 0),
      );

      final reader = controller();
      addTearDown(reader.dispose);
      await reader.load();

      // 0.39 is the end of the second chapter; the hint says the third.
      const resolved = BookLocator(chapter: 2);
      expect(reader.startLocator, resolved);
      expect(reader.resumeNotice, isNull);
      await pumpEventQueue();
      expect(localPlace?.bookLocator, resolved);

      await reader.load();
      expect(reader.startLocator, resolved);
      expect(reader.resumeNotice, isNull);
      expect(localDeleted, isFalse);
      expect(saved, isEmpty);
    });

    test('a newer unsynced place on this device beats an older KOReader '
        'place', () async {
      const localLoc = BookLocator(chapter: 2, block: 8);
      localPlace = LocalReadingPlace(
        locator: ReadingState.encodeBookLocator(localLoc),
        progress: 0.9,
        updatedAt: DateTime.utc(2026, 12, 16, 11, 30),
        deviceId: 'device-pixel-8',
        deviceName: 'Pixel 8',
        pendingSync: true,
      );
      state = ReadingState(
        locator: '{"progress":0.7}',
        progress: 0.7,
        deviceName: 'Paperwhite',
        updatedAt: DateTime.utc(2026, 12, 16, 11, 0),
      );

      final reader = controller();
      addTearDown(reader.dispose);
      await reader.load();

      expect(reader.startLocator, localLoc);
      expect(reader.resumeNotice, isNull);
    });

    test('unnamed other device uses fallback notice copy and dismiss clears '
        'without moving', () async {
      const localLoc = BookLocator(chapter: 1, block: 0);
      const remoteLoc = BookLocator(chapter: 2, block: 8);

      localPlace = LocalReadingPlace(
        locator: ReadingState.encodeBookLocator(localLoc),
        progress: 0.1,
        updatedAt: DateTime.utc(2026, 12, 16, 9, 0),
        deviceId: 'device-pixel-8',
        deviceName: 'Pixel 8',
      );
      state = ReadingState(
        locator: ReadingState.encodeBookLocator(remoteLoc),
        progress: 0.5,
        deviceName: '',
        updatedAt: DateTime.utc(2026, 12, 16, 11, 0),
      );

      final reader = controller();
      addTearDown(reader.dispose);
      await reader.load();

      expect(
        reader.resumeNotice?.message,
        'Picked up where you left off on another device',
      );

      reader.dismissResumeNotice();
      expect(reader.resumeNotice, isNull);
      expect(saved, isEmpty);
    });

    test(
      'server newer from same device or at same locator shows no notice',
      () async {
        const localLoc = BookLocator(chapter: 1, block: 2);
        const newerLoc = BookLocator(chapter: 2, block: 3);

        // Same device name, newer place.
        localPlace = LocalReadingPlace(
          locator: ReadingState.encodeBookLocator(localLoc),
          progress: 0.2,
          updatedAt: DateTime.utc(2026, 12, 16, 9, 0),
          deviceId: 'device-pixel-8',
          deviceName: 'Pixel 8',
        );
        state = ReadingState(
          locator: ReadingState.encodeBookLocator(newerLoc),
          progress: 0.4,
          deviceName: 'Pixel 8',
          updatedAt: DateTime.utc(2026, 12, 16, 10, 0),
        );

        final sameDeviceReader = controller();
        addTearDown(sameDeviceReader.dispose);
        await sameDeviceReader.load();
        expect(sameDeviceReader.startLocator, newerLoc);
        expect(sameDeviceReader.resumeNotice, isNull);

        // Different device name, but identical locator.
        localPlace = LocalReadingPlace(
          locator: ReadingState.encodeBookLocator(newerLoc),
          progress: 0.4,
          updatedAt: DateTime.utc(2026, 12, 16, 10, 0),
          deviceId: 'device-pixel-8',
          deviceName: 'Pixel 8',
        );
        state = ReadingState(
          locator: ReadingState.encodeBookLocator(newerLoc),
          progress: 0.4,
          deviceName: "Dana's iPad",
          updatedAt: DateTime.utc(2026, 12, 16, 11, 0),
        );

        final samePlaceReader = controller();
        addTearDown(samePlaceReader.dispose);
        await samePlaceReader.load();
        expect(samePlaceReader.startLocator, newerLoc);
        expect(samePlaceReader.resumeNotice, isNull);
      },
    );

    test('server unread clears synced local cache so Mark as unread starts at '
        'the beginning', () async {
      localPlace = LocalReadingPlace(
        locator: ReadingState.encodeBookLocator(
          const BookLocator(chapter: 2, block: 1),
        ),
        progress: 0.3,
        updatedAt: DateTime.utc(2026, 12, 16, 9, 0),
        deviceId: 'device-pixel-8',
        deviceName: 'Pixel 8',
        pendingSync: false,
      );
      state = const ReadingState();

      final reader = controller();
      addTearDown(reader.dispose);
      await reader.load();
      await pumpEventQueue();

      expect(reader.startLocator, isNull);
      expect(localDeleted, isTrue);
      expect(localPlace, isNull);
    });
  });

  group('text and page settings (#4853)', () {
    late ReaderSettings? stored;
    late List<ReaderSettings?> kept;

    setUp(() {
      stored = null;
      kept = [];
    });

    BookReaderController open() {
      final reader = BookReaderController(
        path: 'books/treasure-island.epub',
        onReachable: reachable.stream,
        loadLocalPlace: (relPath, {serial}) async => null,
        saveLocalPlace: (relPath, place, {serial}) async {},
        loadDeviceName: () async => 'Pixel 8',
        loadDeviceId: () async => 'dev-1',
        loadManifest: (path, {serial}) async => manifest,
        loadChapter: (path, index, {serial}) async => _blocks(10),
        loadReadingState: (relPath, {serial}) async => const ReadingState(),
        saveReadingState:
            (
              relPath, {
              serial,
              required locator,
              required progress,
              deviceName,
            }) async => const ReadingState(),
        loadReaderSettings: () => stored,
        saveReaderSettings: (settings) async => kept.add(settings),
        loadFont: (font, {regularOnly = false}) async =>
            fontLoads.add('${font.name}${regularOnly ? ' regular' : ''}'),
      );
      addTearDown(reader.dispose);
      return reader;
    }

    test('until something is picked, the size follows the device', () {
      final reader = open()..systemTextScale = 1.5;
      expect(reader.readerSettings, ReaderSettings.startingAt(1.5));
      expect(reader.readerStyle.fontSize, 30);
      expect(kept, isEmpty, reason: 'nothing is kept before a pick');
    });

    test('opens with what the person picked before', () {
      stored = const ReaderSettings(textSize: 43, weight: FontWeight.w700);
      final reader = open()..systemTextScale = 1.5;
      expect(reader.readerSettings, stored);
      expect(reader.readerStyle.fontWeight, FontWeight.w700);
    });

    test('each change is kept, and stays inside the tables', () {
      final reader = open();
      var notified = 0;
      reader.addListener(() => notified++);

      reader.setTextSizeStep(5);
      reader.setWeightStep(2);
      reader.setTextSizeStep(99);
      reader.setWeightStep(-1);

      expect(notified, 4);
      expect(kept.last, ReaderSettings(textSize: ReaderConfig.textSizes.last));
      expect(
        kept[1],
        ReaderSettings(
          textSize: ReaderConfig.textSizes[5],
          weight: FontWeight.w600,
        ),
      );
    });

    test('reset forgets the picks and follows the device again', () {
      stored = const ReaderSettings(textSize: 54, weight: FontWeight.w700);
      final reader = open()..systemTextScale = 1.0;

      reader.resetReaderSettings();

      expect(kept, [null]);
      expect(reader.readerSettings, const ReaderSettings());
    });

    test('page color picks are kept, and Dark or Black is the night '
        'color', () {
      final reader = open();
      final palettes = QuarkReaderPalettes.standard;
      expect(reader.readerPalette(palettes), isNull, reason: 'match the app');

      reader.setPageColor('black');
      expect(reader.readerPalette(palettes), palettes.black);
      expect(kept.last?.nightColor, 'black');

      reader.setPageColor('sepia');
      expect(kept.last?.nightColor, 'black', reason: 'sepia is not a night');
      reader.setPageColor(QuarkReaderPalette.customId);
      reader.setCustomText(const Color(0xFFFFFFFF));
      reader.setCustomPage(const Color(0xFF000000));
      expect(reader.readerPalette(palettes)?.page, const Color(0xFF000000));

      reader.setDarkAtNight(true);
      reader.setNightStart(const TimeOfDay(hour: 22, minute: 30));
      reader.setNightEnd(const TimeOfDay(hour: 6, minute: 15));
      reader.setDimPictures(false);
      expect(
        kept.last,
        const ReaderSettings(
          pageColor: QuarkReaderPalette.customId,
          customPage: Color(0xFF000000),
          customText: Color(0xFFFFFFFF),
          darkAtNight: true,
          nightStart: 22 * 60 + 30,
          nightEnd: 6 * 60 + 15,
          nightColor: 'black',
          dimPictures: false,
        ),
      );

      reader.setPageColor(null);
      expect(kept.last?.pageColor, isNull);
    });

    test('a book opens in the default font, loaded first', () async {
      final reader = open();
      expect(reader.readerSettings.font, ReaderConfig.defaultFont);
      expect(reader.readerStyle.fontFamily, BookFont.newsreader.fontFamily);
      await reader.load();
      expect(fontLoads, ['newsreader']);
    });

    test('opens in the font picked before', () async {
      stored = const ReaderSettings(font: BookFont.openDyslexic);
      final reader = open();
      await reader.load();
      expect(reader.readerStyle.fontFamily, BookFont.openDyslexic.fontFamily);
      expect(fontLoads, ['openDyslexic']);
    });

    test('a font that will not load still opens the book', () async {
      final reader = BookReaderController(
        path: 'books/treasure-island.epub',
        loadManifest: (path, {serial}) async => manifest,
        loadChapter: (path, index, {serial}) async => _blocks(10),
        loadReadingState: (relPath, {serial}) async => const ReadingState(),
        saveReadingState:
            (
              relPath, {
              serial,
              required locator,
              required progress,
              deviceName,
            }) async => const ReadingState(),
        loadReaderSettings: () => stored,
        saveReaderSettings: (settings) async {},
        loadFont: (font, {regularOnly = false}) async =>
            throw Exception('no font'),
      );
      addTearDown(reader.dispose);
      await reader.load();
      expect(reader.isLoading, isFalse);
      expect(reader.manifest, manifest);
    });

    test('picking a font keeps it and loads all its faces', () async {
      final reader = open()..setWeightStep(1);
      reader.setFont(BookFont.literata);
      reader.setFont(BookFont.literata);
      await pumpEventQueue();
      expect(
        kept.last,
        const ReaderSettings(weight: FontWeight.w500, font: BookFont.literata),
      );
      expect(kept, hasLength(2), reason: 'the same font twice is one pick');
      expect(fontLoads, contains('literata'));
      expect(reader.readerStyle.fontFamily, BookFont.literata.fontFamily);
    });

    test('opening the panel loads every font for its name', () async {
      final reader = open()..toggleSettings();
      await pumpEventQueue();
      expect(fontLoads, [
        for (final font in ReaderConfig.fonts) '${font.name} regular',
      ]);
      fontLoads.clear();
      reader.toggleSettings();
      expect(fontLoads, isEmpty, reason: 'closing loads nothing');
    });

    test('reset goes back to the default font', () {
      stored = const ReaderSettings(font: BookFont.geist);
      final reader = open()..resetReaderSettings();
      expect(reader.readerSettings.font, ReaderConfig.defaultFont);
    });

    test('the panel opens and closes', () {
      final reader = open();
      expect(reader.settingsOpen, isFalse);
      reader.toggleSettings();
      expect(reader.settingsOpen, isTrue);
      reader.closeSettings();
      expect(reader.settingsOpen, isFalse);
    });

    test(
      'layout setters clamp to their tables and update readerStyle (#4856)',
      () {
        final reader = open();
        reader.setLineHeightStep(99);
        reader.setSideMarginStep(-1);
        reader.setParagraphStyle(BookParagraphStyle.indent);
        reader.setTextAlign(BookTextAlign.justify);
        reader.setLetterSpacingStep(2);
        reader.setWordSpacingStep(99);

        expect(reader.readerStyle.lineHeight, ReaderConfig.lineHeights.last);
        expect(reader.readerStyle.sideMargin, ReaderConfig.sideMargins.first);
        expect(reader.readerStyle.paragraphSpacing, 0);
        expect(
          reader.readerStyle.paragraphIndent,
          ReaderConfig.paragraphFirstLineIndent,
        );
        expect(reader.readerStyle.textAlign, BookTextAlign.justify);
        expect(
          reader.readerStyle.letterSpacing,
          ReaderConfig.letterSpacings[2],
        );
        expect(reader.readerStyle.wordSpacing, ReaderConfig.wordSpacings.last);
        expect(kept, hasLength(6));

        reader.resetReaderSettings();
        expect(reader.readerStyle.lineHeight, ReaderConfig.defaultLineHeight);
        expect(reader.readerStyle.sideMargin, ReaderConfig.defaultSideMargin);
        expect(
          reader.readerStyle.paragraphSpacing,
          ReaderConfig.paragraphGapSpacing,
        );
        expect(reader.readerStyle.paragraphIndent, 0);
        expect(reader.readerStyle.textAlign, BookTextAlign.left);
        expect(reader.readerStyle.letterSpacing, 0);
        expect(reader.readerStyle.wordSpacing, 0);
      },
    );
  });

  // #4893: the end of the book offers the next in its series.
  group('next in the series', () {
    Book entry(String path, double index, {String series = 'Pirates'}) => Book(
      path: path,
      fileName: path,
      title: path,
      series: series,
      seriesIndex: index,
    );

    test('is asked for once the last chapter is needed', () async {
      library = [
        entry('books/treasure-island.epub', 1),
        entry('books/three.epub', 3),
        entry('books/two.epub', 2),
        entry('books/other.epub', 2, series: 'Other'),
      ];
      final reader = controller();
      addTearDown(reader.dispose);
      await reader.load();

      reader.keepChapters(0, 1);
      await pumpEventQueue();
      expect(listed, 0);
      expect(reader.next, isNull);

      reader.keepChapters(10, 11);
      await pumpEventQueue();
      reader.keepChapters(10, 11);
      await pumpEventQueue();
      expect(listed, 1);
      expect(reader.book?.path, 'books/treasure-island.epub');
      expect(reader.next?.path, 'books/two.epub');
    });

    test('is none for a book in no series, or one the library lacks', () async {
      library = [
        entry('books/treasure-island.epub', 0, series: ''),
        entry('books/two.epub', 2, series: ''),
      ];
      final reader = controller();
      addTearDown(reader.dispose);
      await reader.load();
      reader.keepChapters(10, 11);
      await pumpEventQueue();
      expect(reader.next, isNull);
    });
  });
  group('moving around (#4846)', () {
    // Five chapters of ten blocks, 1000 characters each; block 7 of
    // chapter 3 is where the element `dog` starts.
    List<QuarkDocumentBlock> chapterBlocks(int index) => [
      for (var i = 0; i < 10; i++)
        QuarkDocumentParagraph(
          runs: [QuarkDocumentRun(text: 'Chapter $index, part $i')],
          characters: 1000,
          anchors: index == 3 && i == 7 ? const ['dog'] : const [],
        ),
    ];

    const book = BookManifest(
      title: 'Treasure Island',
      chapterSizes: [100, 100, 100, 100, 100],
      contents: [
        BookContentsEntry(title: 'Cover', chapter: 0),
        BookContentsEntry(
          title: 'Part One',
          chapter: 1,
          children: [
            BookContentsEntry(title: 'The Old Sea-dog', chapter: 1),
            BookContentsEntry(title: 'Black Dog', chapter: 3, anchor: 'dog'),
          ],
        ),
      ],
    );

    late _FakeView view;

    Future<BookReaderController> open({BookManifest manifest = book}) async {
      view = _FakeView();
      final reader = BookReaderController(
        path: 'books/treasure-island.epub',
        loadManifest: (path, {serial}) async => manifest,
        loadChapter: (path, index, {serial}) async {
          fetched.add(index);
          return chapterBlocks(index);
        },
        loadReadingState: (relPath, {serial}) async => const ReadingState(),
        saveReadingState:
            (
              relPath, {
              serial,
              required locator,
              required progress,
              deviceName,
            }) async => const ReadingState(),
        loadReaderSettings: () => null,
        saveReaderSettings: (settings) async {},
        loadFont: (font, {regularOnly = false}) async {},
        listBooks: (sort, filters) async => const [],
        view: view,
      );
      addTearDown(reader.dispose);
      await reader.load();
      return reader;
    }

    test('reads the table of contents from the manifest', () {
      final manifest = BookManifest.fromJson({
        'metadata': {'title': 'Treasure Island'},
        'spine': [
          {'size': 10},
          {'size': 20},
        ],
        'contents': [
          {
            'title': ' Part One ',
            'spine': -1,
            'children': [
              {'title': 'Black Dog', 'spine': 1, 'fragment': 'dog'},
            ],
          },
          'not an entry',
        ],
      });
      expect(manifest.contents, const [
        BookContentsEntry(
          title: 'Part One',
          chapter: -1,
          children: [
            BookContentsEntry(title: 'Black Dog', chapter: 1, anchor: 'dog'),
          ],
        ),
      ]);
      expect(BookManifest.fromJson(const {}).contents, isEmpty);
    });

    test('a contents entry goes to the block its anchor starts at, and '
        'closes the contents', () async {
      final reader = await open();
      reader.toggleContents();
      expect(reader.contentsOpen, isTrue);

      await reader.goToEntry(book.contents[1].children[1]);

      expect(view.jumps, [const BookLocator(chapter: 3, block: 7)]);
      expect(reader.contentsOpen, isFalse);
      expect(reader.currentChapter, 3);
      expect(reader.canGoBack, isTrue);
      expect(reader.backChapterName, 'Cover');
    });

    test('only one panel is open at a time', () async {
      final reader = await open();
      reader.toggleContents();
      reader.toggleSettings();
      expect(reader.settingsOpen, isTrue);
      expect(reader.contentsOpen, isFalse);
      reader.toggleContents();
      expect(reader.contentsOpen, isTrue);
      expect(reader.settingsOpen, isFalse);
    });

    test('back returns to where the reader was, one jump at a time', () async {
      final reader = await open();
      reader.savePosition(const BookLocator(chapter: 1, block: 2));
      await reader.goToChapter(3);
      await reader.followLink(const QuarkDocumentLocator(spine: 4));

      expect(reader.backChapterName, 'Black Dog');
      reader.goBack();
      expect(view.jumps.last, const BookLocator(chapter: 3));
      expect(reader.backChapterName, 'The Old Sea-dog');
      reader.goBack();
      expect(view.jumps.last, const BookLocator(chapter: 1, block: 2));
      expect(reader.canGoBack, isFalse);
      expect(reader.currentChapter, 1);
    });

    test('dismissing forgets the way back', () async {
      final reader = await open();
      await reader.goToChapter(2);
      reader.forgetJumps();
      expect(reader.canGoBack, isFalse);
      expect(reader.backChapterName, isNull);
    });

    test('reading on a few pages from where a jump landed forgets the way '
        'back, a little does not', () async {
      final reader = await open();
      reader.keepChapters(2, 4);
      await pumpEventQueue();
      await reader.goToChapter(3);

      reader.savePosition(const BookLocator(chapter: 3, block: 2));
      expect(reader.canGoBack, isTrue, reason: '2000 characters is not far');

      reader.savePosition(const BookLocator(chapter: 3, block: 6));
      expect(reader.canGoBack, isFalse, reason: '6000 characters is');
    });

    test(
      'the scrubber goes to the chapter and block that far through',
      () async {
        final reader = await open();
        expect(reader.chapterStarts, [0, 0.2, 0.4, 0.6, 0.8]);

        await reader.goToFraction(0.5);
        expect(view.jumps.last, const BookLocator(chapter: 2, block: 5));
        await reader.goToFraction(1);
        expect(view.jumps.last, const BookLocator(chapter: 4, block: 9));
        await reader.goToFraction(0);
        expect(view.jumps.last, const BookLocator(chapter: 0));
        expect(reader.canGoBack, isTrue);
      },
    );

    test('names each chapter by the contents entry it falls under', () async {
      final reader = await open();
      expect(reader.chapterNames, [
        'Cover',
        'The Old Sea-dog',
        'The Old Sea-dog',
        'Black Dog',
        'Black Dog',
      ]);

      final plain = await open(
        manifest: const BookManifest(title: '', chapterSizes: [1, 1]),
      );
      expect(plain.chapterNames, ['Chapter 1', 'Chapter 2']);
    });

    test('a link outside the book\'s chapters goes nowhere', () async {
      final reader = await open();
      await reader.followLink(const QuarkDocumentLocator(spine: 9));
      expect(view.jumps, isEmpty);
      expect(reader.canGoBack, isFalse);
    });

    test(
      'jumping to an unloaded chapter keeps back chip when view echoes the target',
      () async {
        final reader = await open();
        await reader.followLink(const QuarkDocumentLocator(spine: 2));
        expect(reader.canGoBack, isTrue);
        expect(reader.backChapterName, 'Cover');

        // Paged mode reports the jumped-to locator synchronously before
        // keepChapters loads the destination chapter.
        reader.savePosition(const BookLocator(chapter: 2));
        expect(reader.canGoBack, isTrue);
        expect(reader.backChapterName, 'Cover');
      },
    );
  });

  group('footnotes (#4877)', () {
    const book = BookManifest(
      title: 'Moby-Dick',
      chapterSizes: [100, 100, 100],
      contents: [
        BookContentsEntry(title: 'Loomings', chapter: 0),
        BookContentsEntry(title: 'Cetology', chapter: 1),
        BookContentsEntry(title: 'Notes', chapter: 2),
      ],
    );

    late _FakeView view;
    late bool failNotesChapter;

    Future<BookReaderController> open() async {
      view = _FakeView();
      failNotesChapter = false;
      final reader = BookReaderController(
        path: 'books/moby-dick.epub',
        loadManifest: (path, {serial}) async => book,
        loadChapter: (path, index, {serial}) async {
          fetched.add(index);
          if (index == 2 && failNotesChapter) throw const ApiException(500);
          return switch (index) {
            0 => const [
              QuarkDocumentParagraph(
                runs: [QuarkDocumentRun(text: 'Body text.')],
                characters: 10,
              ),
              QuarkDocumentParagraph(
                note: 'fn1',
                anchors: ['fn1'],
                runs: [QuarkDocumentRun(text: 'First paragraph of note 1.')],
                characters: 26,
              ),
              QuarkDocumentParagraph(
                note: 'fn1',
                runs: [QuarkDocumentRun(text: 'Second paragraph of note 1.')],
                characters: 27,
              ),
              QuarkDocumentParagraph(
                anchors: ['plain_anchor'],
                runs: [QuarkDocumentRun(text: 'A plain anchor target.')],
                characters: 22,
              ),
            ],
            2 => const [
              QuarkDocumentParagraph(
                note: 'en4',
                anchors: ['en4'],
                runs: [QuarkDocumentRun(text: 'Endnote from chapter 3.')],
                characters: 23,
              ),
            ],
            _ => _blocks(3),
          };
        },
        loadReadingState: (relPath, {serial}) async => const ReadingState(),
        saveReadingState:
            (
              relPath, {
              serial,
              required locator,
              required progress,
              deviceName,
            }) async => const ReadingState(),
        loadReaderSettings: () => null,
        saveReaderSettings: (settings) async {},
        loadFont: (font, {regularOnly = false}) async {},
        listBooks: (sort, filters) async => const [],
        view: view,
      );
      addTearDown(reader.dispose);
      await reader.load();
      return reader;
    }

    test(
      'opens a same-chapter multi-block note without moving the page',
      () async {
        final reader = await open();
        reader.keepChapters(0, 0);
        await pumpEventQueue();

        await reader.openNote(
          const QuarkDocumentLocator(spine: 0, anchor: 'fn1'),
        );

        expect(reader.openNoteData, isNotNull);
        expect(
          reader.openNoteData!.locator,
          const QuarkDocumentLocator(spine: 0, anchor: 'fn1'),
        );
        expect(reader.openNoteData!.blocks, hasLength(2));
        expect(view.jumps, isEmpty, reason: 'page under the sheet stays put');
        expect(reader.canGoBack, isFalse);
      },
    );

    test('fetches a cross-chapter endnote without moving the page', () async {
      final reader = await open();

      await reader.openNote(
        const QuarkDocumentLocator(spine: 2, anchor: 'en4'),
      );

      expect(fetched, contains(2));
      expect(reader.openNoteData?.blocks, hasLength(1));
      expect(view.jumps, isEmpty);
      expect(reader.currentChapter, 0);
    });

    test('Go to note closes the sheet and jumps with the back chip', () async {
      final reader = await open();
      await reader.openNote(
        const QuarkDocumentLocator(spine: 2, anchor: 'en4'),
      );
      expect(reader.openNoteData, isNotNull);

      await reader.goToOpenNote();

      expect(reader.openNoteData, isNull);
      expect(view.jumps, [const BookLocator(chapter: 2, block: 0)]);
      expect(reader.canGoBack, isTrue);
      expect(reader.backChapterName, 'Loomings');

      reader.goBack();
      expect(view.jumps.last, const BookLocator(chapter: 0));
      expect(reader.canGoBack, isFalse);
    });

    test('a missing note falls back to behaving as a plain link', () async {
      final reader = await open();
      await reader.openNote(
        const QuarkDocumentLocator(spine: 0, anchor: 'plain_anchor'),
      );

      expect(reader.openNoteData, isNull);
      expect(view.jumps, [const BookLocator(chapter: 0, block: 3)]);
      expect(reader.canGoBack, isTrue);
    });

    test('an empty anchor or unreadable note chapter falls back to a plain '
        'link', () async {
      final reader = await open();

      await reader.openNote(const QuarkDocumentLocator(spine: 1));
      expect(reader.openNoteData, isNull);
      expect(view.jumps.last, const BookLocator(chapter: 1, block: 0));

      failNotesChapter = true;
      await reader.openNote(
        const QuarkDocumentLocator(spine: 2, anchor: 'en4'),
      );
      expect(reader.openNoteData, isNull);
      expect(view.jumps.last, const BookLocator(chapter: 2, block: 0));
    });

    test('closing or opening a panel dismisses the open note', () async {
      final reader = await open();
      await reader.openNote(
        const QuarkDocumentLocator(spine: 0, anchor: 'fn1'),
      );
      expect(reader.openNoteData, isNotNull);

      reader.closeNote();
      expect(reader.openNoteData, isNull);

      await reader.openNote(
        const QuarkDocumentLocator(spine: 0, anchor: 'fn1'),
      );
      reader.toggleContents();
      expect(reader.openNoteData, isNull);
      expect(reader.contentsOpen, isTrue);
    });
  });

  group('in-book search (#4876)', () {
    const book = BookManifest(
      title: 'Treasure Island',
      chapterSizes: [100, 100, 100, 100],
      contents: [
        BookContentsEntry(title: 'Cover', chapter: 0),
        BookContentsEntry(title: 'The Old Sea-dog', chapter: 1),
        BookContentsEntry(title: 'Black Dog', chapter: 2),
        BookContentsEntry(title: 'The Black Spot', chapter: 3),
      ],
    );

    BookSearchHit hit({
      required int chapter,
      int block = 1,
      int offset = 0,
      int length = 8,
      String title = '',
      String snippet = 'buried treasure here',
    }) => BookSearchHit(
      locator: BookLocator(chapter: chapter, block: block, offset: offset),
      length: length,
      chapter: title,
      snippet: snippet,
      matchStart: 7,
      matchEnd: 15,
    );

    test('BookSearchPage.fromJson parses hits and optional nextCursor', () {
      final page = BookSearchPage.fromJson({
        'hits': [
          {
            'locator': {'spine': 2, 'block': 4, 'offset': 9},
            'length': 5,
            'chapter': 'Black Dog',
            'snippet': 'some match text',
            'matchStart': 5,
            'matchEnd': 10,
          },
        ],
        'nextCursor': '2.4.14',
      });
      expect(page.nextCursor, '2.4.14');
      expect(page.hits, [
        const BookSearchHit(
          locator: BookLocator(chapter: 2, block: 4, offset: 9),
          length: 5,
          chapter: 'Black Dog',
          snippet: 'some match text',
          matchStart: 5,
          matchEnd: 10,
        ),
      ]);

      final last = BookSearchPage.fromJson({'hits': []});
      expect(last.hits, isEmpty);
      expect(last.nextCursor, isNull);
    });

    test('pages through results via nextCursor until the last page', () async {
      final calls = <(String query, String? cursor)>[];
      final reader = BookReaderController(
        path: 'books/treasure-island.epub',
        loadManifest: (_, {serial}) async => book,
        loadChapter: (_, index, {serial}) async => _blocks(10),
        loadReadingState: (_, {serial}) async => const ReadingState(),
        loadFont: (_, {regularOnly = false}) async {},
        searchBook: (_, query, {serial, cursor}) async {
          calls.add((query, cursor));
          if (cursor == null) {
            return BookSearchPage(
              hits: [
                hit(chapter: 1, block: 1, title: 'The Old Sea-dog'),
                hit(chapter: 1, block: 3, title: ''),
              ],
              nextCursor: '1.3.8',
            );
          }
          if (cursor == '1.3.8') {
            // Simulates a scan-budget page with 0 hits and a cursor.
            return const BookSearchPage(hits: [], nextCursor: '2.0.0');
          }
          return BookSearchPage(
            hits: [hit(chapter: 2, block: 0, title: 'Black Dog')],
          );
        },
      );
      addTearDown(reader.dispose);
      await reader.load();

      await reader.submitSearch('treasure');
      expect(reader.searchHits.length, 2);
      // Empty hit chapter falls back to controller's chapterNames.
      expect(reader.searchHits[1].chapter, 'The Old Sea-dog');
      expect(reader.hasMoreSearch, isTrue);
      expect(reader.hasSearched, isTrue);

      await reader.loadMoreSearchResults();
      expect(reader.searchHits.length, 3);
      expect(reader.searchHits[2].chapter, 'Black Dog');
      expect(reader.hasMoreSearch, isFalse);
      expect(calls, [
        ('treasure', null),
        ('treasure', '1.3.8'),
        ('treasure', '2.0.0'),
      ]);
    });

    test('a new query cancels an older in-flight search', () async {
      final first = Completer<BookSearchPage>();
      final second = Completer<BookSearchPage>();
      final reader = BookReaderController(
        path: 'books/treasure-island.epub',
        loadManifest: (_, {serial}) async => book,
        loadChapter: (_, index, {serial}) async => _blocks(10),
        loadReadingState: (_, {serial}) async => const ReadingState(),
        loadFont: (_, {regularOnly = false}) async {},
        searchBook: (_, query, {serial, cursor}) {
          if (query == 'first') return first.future;
          return second.future;
        },
      );
      addTearDown(reader.dispose);
      await reader.load();

      final pendingFirst = reader.submitSearch('first');
      final pendingSecond = reader.submitSearch('second');

      second.complete(
        BookSearchPage(hits: [hit(chapter: 2, title: 'Black Dog')]),
      );
      await pendingSecond;
      expect(reader.searchHits.single.chapter, 'Black Dog');
      expect(reader.isSearching, isFalse);

      // Late arrival from the canceled query must not overwrite the newer one.
      first.complete(
        BookSearchPage(
          hits: [hit(chapter: 0, title: 'Cover')],
          nextCursor: '0.1.5',
        ),
      );
      await pendingFirst;
      expect(reader.searchHits.single.chapter, 'Black Dog');
      expect(reader.hasMoreSearch, isFalse);
      expect(reader.searchError, isNull);
    });

    test(
      'selectSearchHit jumps with highlight and back chip; next and previous wrap cleanly',
      () async {
        final view = _FakeView();
        final savedSettings = <ReaderSettings?>[];
        final reader = BookReaderController(
          path: 'books/treasure-island.epub',
          view: view,
          loadManifest: (_, {serial}) async => book,
          loadChapter: (_, index, {serial}) async => [
            QuarkDocumentParagraph(
              runs: [const QuarkDocumentRun(text: 'Intro block')],
              characters: 11,
            ),
            QuarkDocumentParagraph(
              // Include a supplementary emoji before the match to test
              // Unicode code-point to UTF-16 conversion.
              runs: [const QuarkDocumentRun(text: '🏴‍☠️ buried treasure')],
              characters: 19,
            ),
          ],
          loadReadingState: (_, {serial}) async => const ReadingState(),
          saveReaderSettings: (s) async => savedSettings.add(s),
          loadFont: (_, {regularOnly = false}) async {},
          searchBook: (_, query, {serial, cursor}) async => BookSearchPage(
            hits: [
              // In '🏴‍☠️ buried treasure':
              // code points: 🏴(0) ZWJ(1) ☠(2) VS16(3) ' '(4) b(5)..d(10) ' '(11) t(12)..e(19)
              hit(chapter: 1, block: 1, offset: 12, length: 8, title: 'Sea'),
              hit(chapter: 2, block: 0, offset: 0, length: 5, title: 'Black'),
              hit(chapter: 3, block: 0, offset: 6, length: 5, title: 'Spot'),
            ],
          ),
        );
        addTearDown(reader.dispose);
        await reader.load();

        reader.openSearch();
        expect(reader.searchOpen, isTrue);
        await reader.submitSearch('treasure');
        expect(reader.searchHits.length, 3);

        // Select first match: closes panel, jumps, highlights, records back chip.
        await reader.selectSearchHit(0);
        expect(reader.searchOpen, isFalse);
        expect(reader.activeSearchIndex, 0);
        expect(reader.canGoBack, isTrue);
        expect(reader.backChapterName, 'Cover');
        // 🏴 is a surrogate pair (2 UTF-16 units), so rune offset 12 -> UTF-16 13.
        expect(
          reader.highlightedRange,
          BookLocatorRange(
            start: const BookLocator(chapter: 1, block: 1, offset: 13),
            end: const BookLocator(chapter: 1, block: 1, offset: 21),
          ),
        );
        expect(
          view.jumps.last,
          const BookLocator(chapter: 1, block: 1, offset: 13),
        );

        // Previous at index 0 wraps to last match (index 2).
        await reader.previousSearchMatch();
        expect(reader.searchOpen, isFalse);
        expect(reader.activeSearchIndex, 2);
        expect(
          view.jumps.last,
          const BookLocator(chapter: 3, block: 0, offset: 6),
        );
        // Original reading place stays as the back destination.
        expect(reader.backChapterName, 'Cover');

        // Next at last match (index 2) wraps back to index 0.
        await reader.nextSearchMatch();
        expect(reader.activeSearchIndex, 0);

        // Next advances to index 1.
        await reader.nextSearchMatch();
        expect(reader.activeSearchIndex, 1);
        expect(
          view.jumps.last,
          const BookLocator(chapter: 2, block: 0, offset: 0),
        );

        // Go back returns to chapter 0 where the reader started.
        reader.goBack();
        expect(view.jumps.last, const BookLocator(chapter: 0));

        // Clear search wipes results and highlight without touching settings.
        reader.clearSearch();
        expect(reader.searchQuery, isEmpty);
        expect(reader.searchHits, isEmpty);
        expect(reader.activeSearchIndex, isNull);
        expect(reader.highlightedRange, isNull);
        expect(savedSettings, isEmpty);
      },
    );

    test(
      'searchForSelection opens search panel, normalizes whitespace, and runs immediately',
      () async {
        final queries = <String>[];
        final reader = BookReaderController(
          path: 'books/treasure-island.epub',
          loadManifest: (_, {serial}) async => book,
          loadChapter: (_, index, {serial}) async => _blocks(4),
          loadReadingState: (_, {serial}) async => const ReadingState(),
          loadFont: (_, {regularOnly = false}) async {},
          searchBook: (_, query, {serial, cursor}) async {
            queries.add(query);
            return BookSearchPage(hits: [hit(chapter: 1, title: 'Sea')]);
          },
        );
        addTearDown(reader.dispose);
        await reader.load();

        await reader.searchForSelection('  buried\n  treasure  ');
        expect(reader.searchOpen, isTrue);
        expect(reader.searchQuery, 'buried treasure');
        expect(queries, ['buried treasure']);
        expect(reader.searchHits.length, 1);
      },
    );

    test(
      'debounced setSearchQuery skips short queries and cancels prior results',
      () async {
        final queries = <String>[];
        final reader = BookReaderController(
          path: 'books/treasure-island.epub',
          searchDebounce: const Duration(milliseconds: 20),
          loadManifest: (_, {serial}) async => book,
          loadChapter: (_, index, {serial}) async => _blocks(4),
          loadReadingState: (_, {serial}) async => const ReadingState(),
          loadFont: (_, {regularOnly = false}) async {},
          searchBook: (_, query, {serial, cursor}) async {
            queries.add(query);
            return BookSearchPage(hits: [hit(chapter: 1, title: 'Sea')]);
          },
        );
        addTearDown(reader.dispose);
        await reader.load();

        reader.setSearchQuery('t');
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(queries, isEmpty);
        expect(reader.hasSearched, isFalse);

        reader.setSearchQuery('tr');
        reader.setSearchQuery('treasure');
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(queries, ['treasure']);
        expect(reader.searchHits.length, 1);

        reader.setSearchQuery('');
        expect(reader.searchHits, isEmpty);
        expect(reader.hasSearched, isFalse);
      },
    );
  });
  group('bookmarks, highlights, and notes (#4870)', () {
    late List<ReadingAnnotation> remoteAnnotations;
    late List<ReadingAnnotation> savedAnnotations;
    late List<String> deletedIds;
    late List<ReaderSettings?> keptSettings;
    late ReaderSettings? storedSettings;
    late int saveFailuresRemaining;
    late int deleteFailuresRemaining;
    late int idCounter;

    List<QuarkDocumentBlock> proseChapter(int index) => [
      QuarkDocumentParagraph(
        runs: [
          QuarkDocumentRun(
            text:
                'Chapter $index opens with Call me Ishmael on a cold morning.',
          ),
        ],
        characters: 58,
      ),
      QuarkDocumentParagraph(
        runs: [
          QuarkDocumentRun(
            text: 'Second paragraph has another memorable passage here.',
          ),
        ],
        characters: 52,
      ),
      QuarkDocumentParagraph(
        runs: [
          QuarkDocumentRun(
            text: 'Third paragraph repeats Call me Ishmael near the end.',
          ),
        ],
        characters: 53,
      ),
    ];

    setUp(() {
      remoteAnnotations = [];
      savedAnnotations = [];
      deletedIds = [];
      keptSettings = [];
      storedSettings = null;
      saveFailuresRemaining = 0;
      deleteFailuresRemaining = 0;
      idCounter = 0;
    });

    BookReaderController openAnnotationsController({
      List<QuarkDocumentBlock> Function(int index)? chapterLoader,
      int retryAttempts = 2,
      _FakeView? view,
    }) {
      final reader = BookReaderController(
        path: 'books/treasure-island.epub',
        view: view,
        loadManifest: (path, {serial}) async => const BookManifest(
          title: 'Treasure Island',
          chapterSizes: [100, 100, 100],
        ),
        loadChapter: (path, index, {serial}) async =>
            (chapterLoader ?? proseChapter)(index),
        loadReadingState: (relPath, {serial}) async => const ReadingState(),
        saveReadingState:
            (
              relPath, {
              serial,
              required locator,
              required progress,
              deviceName,
            }) async => const ReadingState(),
        loadReaderSettings: () => storedSettings,
        saveReaderSettings: (settings) async => keptSettings.add(settings),
        loadFont: (font, {regularOnly = false}) async {},
        listAnnotations: (relPath, {serial}) async => remoteAnnotations,
        saveAnnotation: (annotation) async {
          if (saveFailuresRemaining > 0) {
            saveFailuresRemaining--;
            throw const ApiException(500);
          }
          savedAnnotations.add(annotation);
          return annotation;
        },
        deleteAnnotation: (id) async {
          if (deleteFailuresRemaining > 0) {
            deleteFailuresRemaining--;
            throw const ApiException(500);
          }
          deletedIds.add(id);
        },
        generateId: () => '00000000-0000-4000-8000-00000000000${++idCounter}',
        annotationRetryDelay: Duration.zero,
        annotationRetryAttempts: retryAttempts,
      );
      addTearDown(reader.dispose);
      return reader;
    }

    test(
      'adds, recolors, annotates, and removes a highlight optimistically',
      () async {
        final reader = openAnnotationsController();
        await reader.load();
        reader.keepChapters(0, 0);
        await pumpEventQueue();

        final selection = BookSelection(
          range: BookLocatorRange(
            start: const BookLocator(chapter: 0, block: 0, offset: 26),
            end: const BookLocator(chapter: 0, block: 0, offset: 41),
          ),
          text: 'Call me Ishmael',
        );

        // Add: immediately visible optimistically in default yellow.
        final addFuture = reader.addHighlight(selection);
        expect(reader.highlights, hasLength(1));
        expect(reader.highlights.single.color, BookHighlightColor.yellow);
        final added = await addFuture;
        expect(added, isNotNull);
        expect(savedAnnotations, hasLength(1));
        expect(savedAnnotations.single.color, BookHighlightColor.yellow);

        // Recolor: updates mark and remembers green as last color used.
        await reader.recolorHighlight(added!.id, BookHighlightColor.green);
        expect(reader.highlights.single.color, BookHighlightColor.green);
        expect(reader.lastHighlightColor, BookHighlightColor.green);
        expect(keptSettings.last?.highlightColor, BookHighlightColor.green);

        // Next highlight inherits the last color used (green).
        final secondSelection = BookSelection(
          range: BookLocatorRange(
            start: const BookLocator(chapter: 0, block: 1, offset: 0),
            end: const BookLocator(chapter: 0, block: 1, offset: 16),
          ),
          text: 'Second paragraph',
        );
        final second = await reader.addHighlight(secondSelection);
        expect(second?.color, BookHighlightColor.green);

        // Annotate: adds, edits, and clears note on the first highlight.
        await reader.updateHighlightNote(added.id, '  Great opening line  ');
        expect(
          reader.highlights.firstWhere((h) => h.id == added.id).note,
          'Great opening line',
        );
        expect(savedAnnotations.last.note, 'Great opening line');

        await reader.updateHighlightNote(added.id, '');
        expect(
          reader.highlights.firstWhere((h) => h.id == added.id).hasNote,
          isFalse,
        );

        // Remove: disappears immediately and deletes on server.
        final removeFuture = reader.removeAnnotation(added.id);
        expect(reader.highlights, hasLength(1));
        await removeFuture;
        expect(deletedIds, [added.id]);
        expect(reader.annotationError, isNull);
      },
    );

    test('toggles a page bookmark on and off for the visible range', () async {
      final reader = openAnnotationsController();
      await reader.load();
      reader.setVisibleRange(
        BookLocatorRange(
          start: const BookLocator(chapter: 0, block: 0),
          end: const BookLocator(chapter: 0, block: 2),
        ),
      );
      expect(reader.isCurrentPageBookmarked, isFalse);

      await reader.toggleBookmark();
      expect(reader.isCurrentPageBookmarked, isTrue);
      expect(reader.bookmarks, [const BookLocator(chapter: 0, block: 0)]);
      expect(savedAnnotations.single.kind, ReadingAnnotationKind.bookmark);

      // Moving to another page shows not bookmarked.
      reader.setVisibleRange(
        BookLocatorRange(
          start: const BookLocator(chapter: 1, block: 0),
          end: const BookLocator(chapter: 1, block: 2),
        ),
      );
      expect(reader.isCurrentPageBookmarked, isFalse);

      // Returning to page 0 shows bookmarked again, and tapping toggles off.
      reader.setVisibleRange(
        BookLocatorRange(
          start: const BookLocator(chapter: 0, block: 0),
          end: const BookLocator(chapter: 0, block: 2),
        ),
      );
      expect(reader.isCurrentPageBookmarked, isTrue);
      await reader.toggleBookmark();
      expect(reader.isCurrentPageBookmarked, isFalse);
      expect(reader.bookmarks, isEmpty);
      expect(deletedIds, hasLength(1));
    });

    test(
      'retries automatically after a failed save and succeeds without error',
      () async {
        saveFailuresRemaining = 2; // Fails first two tries, succeeds on 3rd.
        final reader = openAnnotationsController(retryAttempts: 2);
        await reader.load();

        final selection = BookSelection(
          range: BookLocatorRange(
            start: const BookLocator(chapter: 0, block: 0, offset: 0),
            end: const BookLocator(chapter: 0, block: 0, offset: 9),
          ),
          text: 'Chapter 0',
        );
        final saved = await reader.addHighlight(selection);
        expect(saved, isNotNull);
        expect(reader.highlights, hasLength(1));
        expect(savedAnnotations, hasLength(1));
        expect(reader.annotationError, isNull);
      },
    );

    test(
      'rolls back and reports Errors.message when every retry fails',
      () async {
        saveFailuresRemaining = 5;
        final reader = openAnnotationsController(retryAttempts: 2);
        await reader.load();

        final selection = BookSelection(
          range: BookLocatorRange(
            start: const BookLocator(chapter: 0, block: 0, offset: 0),
            end: const BookLocator(chapter: 0, block: 0, offset: 9),
          ),
          text: 'Chapter 0',
        );
        final saved = await reader.addHighlight(selection);
        expect(saved, isNull);
        expect(reader.highlights, isEmpty);
        expect(
          reader.annotationError,
          Errors.message(const ApiException(500), 'save your highlight'),
        );
        reader.clearAnnotationError();
        expect(reader.annotationError, isNull);
      },
    );

    test(
      're-anchors a moved highlight to the nearest match and keeps unanchored marks rather than dropping them',
      () async {
        final shifted = ReadingAnnotation(
          id: '11111111-1111-4111-8111-111111111111',
          relPath: 'books/treasure-island.epub',
          kind: ReadingAnnotationKind.highlight,
          // Stored locator points at block 2 offset 0 (which no longer matches),
          // closest to block 2's occurrence of "Call me Ishmael".
          startLocator: ReadingState.encodeBookLocator(
            const BookLocator(chapter: 0, block: 2, offset: 0),
          ),
          endLocator: ReadingState.encodeBookLocator(
            const BookLocator(chapter: 0, block: 2, offset: 15),
          ),
          progress: 0.2,
          excerpt: 'Call me Ishmael',
          color: BookHighlightColor.blue,
        );
        final missing = ReadingAnnotation(
          id: '22222222-2222-4222-8222-222222222222',
          relPath: 'books/treasure-island.epub',
          kind: ReadingAnnotationKind.highlight,
          startLocator: ReadingState.encodeBookLocator(
            const BookLocator(chapter: 0, block: 0, offset: 0),
          ),
          endLocator: ReadingState.encodeBookLocator(
            const BookLocator(chapter: 0, block: 0, offset: 12),
          ),
          progress: 0.3,
          excerpt: 'Removed in revised edition',
          note: 'Still keep this note',
          color: BookHighlightColor.pink,
        );
        remoteAnnotations = [shifted, missing];

        final reader = openAnnotationsController();
        await reader.load();
        reader.keepChapters(0, 0);
        await pumpEventQueue();

        // Shifted highlight re-anchored to block 2's occurrence (closest to its
        // stored block 2 locator) rather than block 0's occurrence.
        expect(
          reader.anchorStatusOf(shifted.id),
          AnnotationAnchorStatus.reAnchored,
        );
        expect(reader.highlights, hasLength(1));
        expect(reader.highlights.single.id, shifted.id);
        expect(reader.highlights.single.range.start.block, 2);
        expect(
          reader.highlights.single.range.start.offset,
          'Third paragraph repeats '.length,
        );
        expect(
          reader.highlights.single.range.end.offset,
          'Third paragraph repeats Call me Ishmael'.length,
        );

        // Missing excerpt is kept in annotations & unanchoredAnnotations rather
        // than silently dropped.
        expect(
          reader.anchorStatusOf(missing.id),
          AnnotationAnchorStatus.unanchored,
        );
        expect(reader.annotations, hasLength(2));
        expect(reader.unanchoredAnnotations.map((a) => a.id), [missing.id]);
        expect(
          ResolvedHighlightAnchor.notFoundLabel,
          'not found in this edition',
        );
      },
    );

    ReadingAnnotation bookmarkAt(
      String id,
      BookLocator locator, {
      String excerpt = '',
    }) => ReadingAnnotation(
      id: id,
      relPath: 'books/treasure-island.epub',
      kind: ReadingAnnotationKind.bookmark,
      startLocator: ReadingState.encodeBookLocator(locator),
      progress: 0.1,
      excerpt: excerpt,
    );

    test(
      'a bookmark follows its text in a replaced edition, and one whose text is gone is kept (#5447)',
      () async {
        // Saved in an edition where the second paragraph was the first.
        final moved = bookmarkAt(
          '11111111-1111-4111-8111-111111111111',
          const BookLocator(chapter: 0, block: 0, offset: 7),
          excerpt: 'paragraph has another memorable passage here.',
        );
        final unchanged = bookmarkAt(
          '22222222-2222-4222-8222-222222222222',
          const BookLocator(chapter: 0, block: 2, offset: 6),
          excerpt: 'paragraph repeats Call me Ishmael near the end.',
        );
        final missing = bookmarkAt(
          '33333333-3333-4333-8333-333333333333',
          const BookLocator(chapter: 0, block: 1),
          excerpt: 'Removed in revised edition',
        );
        final picture = bookmarkAt(
          '44444444-4444-4444-8444-444444444444',
          const BookLocator(chapter: 0, block: 1, offset: 3),
        );
        remoteAnnotations = [moved, unchanged, missing, picture];

        final view = _FakeView();
        final reader = openAnnotationsController(view: view);
        await reader.load();
        reader.keepChapters(0, 0);
        await pumpEventQueue();

        expect(
          reader.anchorStatusOf(moved.id),
          AnnotationAnchorStatus.reAnchored,
        );
        expect(
          reader.anchorStatusOf(unchanged.id),
          AnnotationAnchorStatus.anchored,
        );
        expect(
          reader.anchorStatusOf(missing.id),
          AnnotationAnchorStatus.unanchored,
        );
        expect(
          reader.anchorStatusOf(picture.id),
          AnnotationAnchorStatus.anchored,
        );
        // The ribbon is drawn where the text is now, and not at all for the
        // bookmark whose text is gone.
        expect(
          reader.bookmarks,
          unorderedEquals(const [
            BookLocator(chapter: 0, block: 1, offset: 7),
            BookLocator(chapter: 0, block: 2, offset: 6),
            BookLocator(chapter: 0, block: 1, offset: 3),
          ]),
        );
        expect(reader.annotations, hasLength(4));
        expect(reader.unanchoredAnnotations.map((a) => a.id), [missing.id]);

        // The page's bookmark button follows the text too.
        reader.setVisibleRange(
          BookLocatorRange(
            start: const BookLocator(chapter: 0, block: 0),
            end: const BookLocator(chapter: 0, block: 1),
          ),
        );
        expect(reader.currentPageBookmark, isNull);
        reader.setVisibleRange(
          BookLocatorRange(
            start: const BookLocator(chapter: 0, block: 1, offset: 5),
            end: const BookLocator(chapter: 0, block: 2),
          ),
        );
        expect(reader.currentPageBookmark?.id, moved.id);

        final entries = {
          for (final entry in reader.notebookEntries) entry.id: entry,
        };
        expect(
          entries[missing.id]?.unanchoredLabel,
          ResolvedHighlightAnchor.notFoundLabel,
        );
        expect(entries[moved.id]?.unanchoredLabel, isNull);

        // A jump from the notebook lands on the text, and goes nowhere for
        // the bookmark that has none.
        await reader.goToAnnotation(missing.id);
        expect(view.jumps, isEmpty);
        await reader.goToAnnotation(moved.id);
        expect(view.jumps, const [
          BookLocator(chapter: 0, block: 1, offset: 7),
        ]);
      },
    );

    test(
      'a bookmark whose text moved to the next chapter is found once that chapter loads (#5447)',
      () async {
        final moved = bookmarkAt(
          '11111111-1111-4111-8111-111111111111',
          const BookLocator(chapter: 0, block: 0),
          excerpt: 'Chapter 1 opens with Call me Ishmael on a cold morning.',
        );
        remoteAnnotations = [moved];

        final reader = openAnnotationsController();
        await reader.load();
        expect(reader.anchorStatusOf(moved.id), AnnotationAnchorStatus.pending);
        expect(reader.bookmarks, const [BookLocator(chapter: 0)]);

        reader.keepChapters(0, 1);
        await pumpEventQueue();
        expect(
          reader.anchorStatusOf(moved.id),
          AnnotationAnchorStatus.reAnchored,
        );
        expect(reader.bookmarks, const [BookLocator(chapter: 1)]);
      },
    );

    test(
      'progress through a block of emoji reaches its end only at its end (#5447)',
      () async {
        // Ten emoji: ten characters as the Quark counts them, twenty UTF-16
        // code units as a locator's offset does.
        final emoji = '\u{1F600}' * 10;
        final reader = openAnnotationsController(
          chapterLoader: (index) => [
            QuarkDocumentParagraph(
              runs: [QuarkDocumentRun(text: emoji)],
              characters: 10,
            ),
            const QuarkDocumentParagraph(
              runs: [QuarkDocumentRun(text: 'Line one\nline two.')],
              characters: 17,
            ),
          ],
        );
        await reader.load();
        reader.keepChapters(0, 0);
        await pumpEventQueue();

        // How far through the chapter's 27 characters a place is.
        Matcher charactersIn(int count) => closeTo(count / 27 / 3, 1e-9);
        double at(int block, int offset) => reader.progressAt(
          BookLocator(chapter: 0, block: block, offset: offset),
        );
        expect(at(0, 10), charactersIn(5));
        expect(at(0, 20), charactersIn(10));
        expect(at(0, 99), charactersIn(10));
        // A line break is not one of the Quark's characters.
        expect(at(1, 9), charactersIn(18));
      },
    );
  });

  group('Notebook and export (#4871)', () {
    const richManifest = BookManifest(
      title: 'Treasure Island',
      authors: ['Robert Louis Stevenson'],
      chapterSizes: [100, 100, 100],
      contents: [
        BookContentsEntry(title: 'The Old Sea-dog', chapter: 0),
        BookContentsEntry(title: 'Black Dog', chapter: 1),
        BookContentsEntry(title: 'The Black Spot', chapter: 2),
      ],
    );

    test('BookManifest.fromJson parses metadata.authors', () {
      final parsed = BookManifest.fromJson({
        'metadata': {
          'title': 'Good Omens',
          'authors': [
            {'name': 'Terry Pratchett'},
            {'name': '  '},
            {'name': 'Neil Gaiman'},
          ],
        },
        'spine': [
          {'size': 100},
        ],
      });
      expect(parsed.title, 'Good Omens');
      expect(parsed.authors, ['Terry Pratchett', 'Neil Gaiman']);
    });

    test(
      'builds reading-order notebookEntries with chapter titles and unanchored '
      'labels, and jumps with back-chip history',
      () async {
        final view = _FakeView();
        final ch0Mark = ReadingAnnotation(
          id: 'bm-0',
          relPath: 'books/treasure-island.epub',
          kind: ReadingAnnotationKind.bookmark,
          startLocator: ReadingState.encodeBookLocator(
            const BookLocator(chapter: 0, block: 0, offset: 0),
          ),
          progress: 0.05,
          excerpt: 'Paragraph 0',
        );
        final ch2Mark = ReadingAnnotation(
          id: 'hl-2',
          relPath: 'books/treasure-island.epub',
          kind: ReadingAnnotationKind.highlight,
          startLocator: ReadingState.encodeBookLocator(
            const BookLocator(chapter: 2, block: 0, offset: 0),
          ),
          endLocator: ReadingState.encodeBookLocator(
            const BookLocator(chapter: 2, block: 0, offset: 11),
          ),
          progress: 0.67,
          excerpt: 'Paragraph 0',
          note: 'Chapter 3 mark',
          color: BookHighlightColor.green,
        );
        final lostMark = ReadingAnnotation(
          id: 'hl-lost',
          relPath: 'books/treasure-island.epub',
          kind: ReadingAnnotationKind.highlight,
          startLocator: ReadingState.encodeBookLocator(
            const BookLocator(chapter: 0, block: 0, offset: 0),
          ),
          endLocator: ReadingState.encodeBookLocator(
            const BookLocator(chapter: 0, block: 0, offset: 5),
          ),
          progress: 0.1,
          excerpt: 'Text that no longer exists in this edition',
          color: BookHighlightColor.blue,
        );

        final reader = BookReaderController(
          path: 'books/treasure-island.epub',
          view: view,
          loadManifest: (path, {serial}) async => richManifest,
          loadChapter: (path, index, {serial}) async => _blocks(2),
          loadReadingState: (relPath, {serial}) async => const ReadingState(),
          saveReadingState:
              (
                relPath, {
                serial,
                required locator,
                required progress,
                deviceName,
              }) async => const ReadingState(),
          loadReaderSettings: () => null,
          saveReaderSettings: (_) async {},
          listBooks: (sort, filters) async => const [],
          loadFont: (font, {regularOnly = false}) async {},
          listAnnotations: (relPath, {serial}) async => [
            ch2Mark,
            lostMark,
            ch0Mark,
          ],
          saveAnnotation: (a) async => a,
          deleteAnnotation: (_) async {},
          annotationRetryDelay: Duration.zero,
        );
        addTearDown(reader.dispose);

        await reader.load();
        reader.keepChapters(0, 0);
        await pumpEventQueue();

        final entries = reader.notebookEntries;
        expect(entries.map((e) => e.id), ['bm-0', 'hl-lost', 'hl-2']);
        expect(entries[0].chapterTitle, 'The Old Sea-dog');
        expect(entries[1].unanchoredLabel, 'not found in this edition');
        expect(entries[2].chapterTitle, 'The Black Spot');

        reader.toggleNotebook();
        expect(reader.notebookOpen, isTrue);

        // Unanchored mark does not jump or close notebook.
        await reader.goToAnnotation('hl-lost');
        expect(reader.notebookOpen, isTrue);
        expect(view.jumps, isEmpty);

        // Anchored mark closes notebook, jumps, and records Back chip state.
        await reader.goToAnnotation('hl-2');
        expect(reader.notebookOpen, isFalse);
        expect(view.jumps, [
          const BookLocator(chapter: 2, block: 0, offset: 0),
        ]);
        expect(reader.canGoBack, isTrue);
        expect(reader.backChapterName, 'The Old Sea-dog');

        reader.goBack();
        expect(view.jumps.last, const BookLocator(chapter: 0));
      },
    );

    test(
      'records annotation load error without failing book open and reloads on retry',
      () async {
        var shouldFail = true;
        final reader = BookReaderController(
          path: 'books/treasure-island.epub',
          loadManifest: (path, {serial}) async => richManifest,
          loadChapter: (path, index, {serial}) async => _blocks(1),
          loadReadingState: (relPath, {serial}) async => const ReadingState(),
          saveReadingState:
              (
                relPath, {
                serial,
                required locator,
                required progress,
                deviceName,
              }) async => const ReadingState(),
          loadReaderSettings: () => null,
          saveReaderSettings: (_) async {},
          listBooks: (sort, filters) async => const [],
          loadFont: (font, {regularOnly = false}) async {},
          listAnnotations: (relPath, {serial}) async {
            if (shouldFail) throw const ApiException(500);
            return [
              ReadingAnnotation(
                id: 'bm-1',
                relPath: relPath,
                kind: ReadingAnnotationKind.bookmark,
                startLocator: ReadingState.encodeBookLocator(
                  const BookLocator(chapter: 0),
                ),
                progress: 0,
                excerpt: 'Paragraph 0',
              ),
            ];
          },
          saveAnnotation: (a) async => a,
          deleteAnnotation: (_) async {},
          annotationRetryDelay: Duration.zero,
        );
        addTearDown(reader.dispose);

        await reader.load();
        expect(reader.error, isNull);
        expect(reader.annotationsLoadError, isA<ApiException>());
        expect(reader.notebookEntries, isEmpty);

        shouldFail = false;
        await reader.reloadAnnotations();
        expect(reader.annotationsLoadError, isNull);
        expect(reader.notebookEntries.map((e) => e.id), ['bm-1']);
      },
    );

    test(
      'edits a note on a bookmark or highlight and exports Markdown to Files',
      () async {
        final saved = <ReadingAnnotation>[];
        final uploads =
            <({String folder, String name, String content, bool keepBoth})>[];
        final bm = ReadingAnnotation(
          id: 'bm-1',
          relPath: 'books/treasure-island.epub',
          kind: ReadingAnnotationKind.bookmark,
          startLocator: ReadingState.encodeBookLocator(
            const BookLocator(chapter: 0),
          ),
          progress: 0.1,
          excerpt: 'Opening line',
        );
        final reader = BookReaderController(
          path: 'books/treasure-island.epub',
          loadManifest: (path, {serial}) async => richManifest,
          loadChapter: (path, index, {serial}) async => _blocks(1),
          loadReadingState: (relPath, {serial}) async => const ReadingState(),
          saveReadingState:
              (
                relPath, {
                serial,
                required locator,
                required progress,
                deviceName,
              }) async => const ReadingState(),
          loadReaderSettings: () => null,
          saveReaderSettings: (_) async {},
          listBooks: (sort, filters) async => const [],
          loadFont: (font, {regularOnly = false}) async {},
          listAnnotations: (relPath, {serial}) async => [bm],
          saveAnnotation: (a) async {
            saved.add(a);
            return a;
          },
          deleteAnnotation: (_) async {},
          listFiles: (_) async => const <FileNode>[],
          uploadBytes:
              (
                folder,
                name,
                bytes, {
                serial,
                overwrite = false,
                keepBoth = false,
              }) async {
                uploads.add((
                  folder: folder,
                  name: name,
                  content: utf8.decode(bytes),
                  keepBoth: keepBoth,
                ));
                return ['/$folder/$name'];
              },
          annotationRetryDelay: Duration.zero,
        );
        addTearDown(reader.dispose);

        await reader.load();
        await reader.updateAnnotationNote('bm-1', 'Bookmark note');
        expect(saved.single.note, 'Bookmark note');

        final fileName = await reader.exportNotesToFolder('/Notes');
        expect(fileName, 'Treasure Island - notes.md');
        expect(uploads, hasLength(1));
        expect(uploads.single.folder, 'Notes');
        expect(uploads.single.name, 'Treasure Island - notes.md');
        expect(uploads.single.keepBoth, isTrue);
        expect(uploads.single.content, contains('# Treasure Island'));
        expect(uploads.single.content, contains('By Robert Louis Stevenson'));
        expect(uploads.single.content, contains('Bookmark note'));
      },
    );
  });

  group('progress footer (#4851)', () {
    test('cycles and persists progressDisplay locally on device', () async {
      final kept = <ReaderSettings?>[];
      final reader = BookReaderController(
        path: 'books/treasure-island.epub',
        onReachable: const Stream<void>.empty(),
        loadLocalPlace: (relPath, {serial}) async => null,
        saveLocalPlace: (relPath, place, {serial}) async {},
        deleteLocalPlace: (relPath, {serial}) async {},
        loadDeviceName: () async => 'Test Device',
        loadDeviceId: () async => 'device-test',
        loadManifest: (path, {serial}) async => manifest,
        loadChapter: (path, index, {serial}) async => _blocks(10),
        loadReadingState: (relPath, {serial}) async => const ReadingState(),
        saveReadingState:
            (
              relPath, {
              serial,
              required locator,
              required progress,
              deviceName,
            }) async => const ReadingState(),
        loadReaderSettings: () => null,
        saveReaderSettings: (settings) async => kept.add(settings),
        listBooks: (sort, filters) async => const [],
        loadFont: (font, {regularOnly = false}) async {},
      );
      addTearDown(reader.dispose);
      expect(
        reader.readerSettings.progressDisplay,
        ReaderConfig.defaultProgressDisplay,
      );

      final seen = <BookProgressDisplay>[];
      for (var i = 0; i < BookProgressDisplay.values.length; i++) {
        reader.cycleProgressDisplay();
        seen.add(reader.readerSettings.progressDisplay);
      }
      expect(seen, [
        BookProgressDisplay.percent,
        BookProgressDisplay.chapterTimeLeft,
        BookProgressDisplay.bookTimeLeft,
        BookProgressDisplay.clock,
        BookProgressDisplay.none,
        BookProgressDisplay.page,
      ]);
      expect(kept, hasLength(BookProgressDisplay.values.length));

      reader.setProgressDisplay(BookProgressDisplay.clock);
      expect(reader.readerSettings.progressDisplay, BookProgressDisplay.clock);
      expect(kept.last?.progressDisplay, BookProgressDisplay.clock);
    });

    test(
      'paged mode uses real page metrics and updates with layout changes',
      () async {
        const threeChapters = BookManifest(
          title: 'Treasure Island',
          chapterSizes: [10000, 10000, 10000],
        );
        final reader = controller(book: threeChapters);
        addTearDown(reader.dispose);
        await reader.load();

        // Chapter 0 paginated into 10 pages -> chapters 1 and 2 estimate 10 each.
        reader.updatePageMetrics(
          const BookPageMetrics(
            chapter: 0,
            pageInChapter: 2,
            chapterPageCount: 10,
            chapterComplete: true,
            knownChapterPages: {0: 10},
          ),
        );
        expect(reader.pageNumbers, (current: 3, total: 30));

        // Larger text size re-paginates chapter 0 into 20 pages -> total doubles.
        reader.updatePageMetrics(
          const BookPageMetrics(
            chapter: 0,
            pageInChapter: 5,
            chapterPageCount: 20,
            chapterComplete: true,
            knownChapterPages: {0: 20},
          ),
        );
        expect(reader.pageNumbers, (current: 6, total: 60));

        // Exact page counts for all chapters use the exact sum.
        reader.updatePageMetrics(
          const BookPageMetrics(
            chapter: 1,
            pageInChapter: 4,
            chapterPageCount: 15,
            chapterComplete: true,
            knownChapterPages: {0: 20, 1: 15, 2: 12},
          ),
        );
        expect(reader.pageNumbers, (current: 25, total: 47));
      },
    );

    test('scrolling mode uses fixed characters per page and does not jump as '
        'chapters load', () async {
      const scrollBook = BookManifest(
        title: 'Long Scroll',
        chapterSizes: [15000, 15000, 15000],
      );
      final reader = BookReaderController(
        path: 'books/long-scroll.epub',
        loadReaderSettings: () =>
            const ReaderSettings(readingMode: BookReadingMode.scrolling),
        onReachable: const Stream<void>.empty(),
        loadLocalPlace: (relPath, {serial}) async => null,
        saveLocalPlace: (relPath, place, {serial}) async {},
        deleteLocalPlace: (relPath, {serial}) async {},
        loadDeviceName: () async => 'Test Device',
        loadDeviceId: () async => 'device-test',
        loadManifest: (path, {serial}) async => scrollBook,
        loadChapter: (path, index, {serial}) async => [
          for (var i = 0; i < 10; i++)
            QuarkDocumentParagraph(
              runs: [QuarkDocumentRun(text: 'Ch $index block $i')],
              characters: 500 + index * 300,
            ),
        ],
        loadReadingState: (relPath, {serial}) async => const ReadingState(),
        saveReadingState:
            (
              relPath, {
              serial,
              required locator,
              required progress,
              deviceName,
            }) async => const ReadingState(),
        saveReaderSettings: (settings) async {},
        listBooks: (sort, filters) async => const [],
        loadFont: (font, {regularOnly = false}) async {},
      );
      addTearDown(reader.dispose);
      await reader.load();

      const expectedTotal = 45000 ~/ BookReaderConfig.charactersPerScrollPage;
      expect(reader.pageNumbers, (current: 1, total: expectedTotal));

      // Loading chapters with varying actual character densities must not make
      // the scrolling total page count jump.
      reader.keepChapters(0, 0);
      await pumpEventQueue();
      expect(reader.pageNumbers?.total, expectedTotal);

      reader.keepChapters(1, 2);
      await pumpEventQueue();
      reader.savePosition(const BookLocator(chapter: 1, block: 0));
      expect(reader.pageNumbers, (current: 11, total: expectedTotal));

      reader.savePosition(const BookLocator(chapter: 2, block: 5));
      expect(reader.pageNumbers?.total, expectedTotal);
      expect(reader.pageNumbers!.current, greaterThan(20));
    });

    test(
      'time left falls as pages turn and adapts while ignoring idle pauses',
      () async {
        var now = DateTime(2026, 12, 17, 20, 0);
        const book = BookManifest(
          title: 'Pace Test',
          chapterSizes: [6000, 6000],
        );
        final reader = BookReaderController(
          path: 'books/pace.epub',
          clock: () => now,
          onReachable: const Stream<void>.empty(),
          loadLocalPlace: (relPath, {serial}) async => null,
          saveLocalPlace: (relPath, place, {serial}) async {},
          deleteLocalPlace: (relPath, {serial}) async {},
          loadDeviceName: () async => 'Test Device',
          loadDeviceId: () async => 'device-test',
          loadManifest: (path, {serial}) async => book,
          loadChapter: (path, index, {serial}) async => [
            for (var i = 0; i < 6; i++)
              QuarkDocumentParagraph(
                runs: [QuarkDocumentRun(text: 'Block $i')],
                characters: 1000,
              ),
          ],
          loadReadingState: (relPath, {serial}) async => const ReadingState(),
          saveReadingState:
              (
                relPath, {
                serial,
                required locator,
                required progress,
                deviceName,
              }) async => const ReadingState(),
          loadReaderSettings: () => null,
          saveReaderSettings: (settings) async {},
          listBooks: (sort, filters) async => const [],
          loadFont: (font, {regularOnly = false}) async {},
        );
        addTearDown(reader.dispose);
        await reader.load();
        reader.keepChapters(0, 1);
        await pumpEventQueue();

        // Default pace (1500 cpm): 6000 chars in chapter -> 4 min, 12000 in book -> 8 min.
        expect(reader.chapterTimeLeft, const Duration(minutes: 4));
        expect(reader.bookTimeLeft, const Duration(minutes: 8));

        // Turn 3 blocks of 1000 chars each at 1 min/block (1000 cpm).
        for (var b = 1; b <= 3; b++) {
          now = now.add(const Duration(minutes: 1));
          reader.savePosition(BookLocator(chapter: 0, block: b));
        }
        // Pace is now 1000 cpm, with 3000 chars left in chapter (3 min) and 9000 in book (9 min).
        expect(reader.paceEstimator.hasEnoughData, isTrue);
        expect(reader.paceEstimator.charactersPerMinute, closeTo(1000, 0.1));
        expect(reader.chapterTimeLeft, const Duration(minutes: 3));
        expect(reader.bookTimeLeft, const Duration(minutes: 9));

        // Idle pause > 3 min (10 min) before next block turn is ignored.
        now = now.add(const Duration(minutes: 10));
        reader.savePosition(const BookLocator(chapter: 0, block: 4));
        expect(reader.paceEstimator.charactersPerMinute, closeTo(1000, 0.1));
        expect(reader.chapterTimeLeft, const Duration(minutes: 2));
        expect(reader.bookTimeLeft, const Duration(minutes: 8));
      },
    );

    testWidgets('clock mode schedules minute updates using clock', (
      tester,
    ) async {
      var now = DateTime(2026, 12, 17, 21, 42, 40);
      final reader = BookReaderController(
        path: 'books/clock.epub',
        clock: () => now,
        onReachable: const Stream<void>.empty(),
        loadLocalPlace: (relPath, {serial}) async => null,
        saveLocalPlace: (relPath, place, {serial}) async {},
        deleteLocalPlace: (relPath, {serial}) async {},
        loadDeviceName: () async => 'Test Device',
        loadDeviceId: () async => 'device-test',
        loadManifest: (path, {serial}) async => manifest,
        loadChapter: (path, index, {serial}) async => _blocks(4),
        loadReadingState: (relPath, {serial}) async => const ReadingState(),
        saveReadingState:
            (
              relPath, {
              serial,
              required locator,
              required progress,
              deviceName,
            }) async => const ReadingState(),
        loadReaderSettings: () =>
            const ReaderSettings(progressDisplay: BookProgressDisplay.clock),
        saveReaderSettings: (settings) async {},
        listBooks: (sort, filters) async => const [],
        loadFont: (font, {regularOnly = false}) async {},
      );
      addTearDown(reader.dispose);
      await reader.load();

      var notifications = 0;
      reader.addListener(() => notifications++);

      now = DateTime(2026, 12, 17, 21, 43, 0);
      await tester.pump(const Duration(seconds: 20));
      expect(notifications, 1);

      now = DateTime(2026, 12, 17, 21, 44, 0);
      await tester.pump(const Duration(minutes: 1));
      expect(notifications, 2);
    });
  });

  group('auto-advance (#4915)', () {
    const twoChapterBook = BookManifest(
      title: 'Treasure Island',
      chapterSizes: [2000, 2000],
    );

    BookReaderController makeReader({
      required DateTime Function() clock,
      required List<bool> wakelockEvents,
      required _FakeView fakeView,
      BookReadingMode mode = BookReadingMode.paged,
      ReaderSettings? storedSettings,
      List<ReaderSettings?>? keptSettings,
      ReadingPaceEstimator? paceEstimator,
    }) => BookReaderController(
      path: 'books/treasure-island.epub',
      view: fakeView,
      clock: clock,
      onReachable: const Stream<void>.empty(),
      loadLocalPlace: (relPath, {serial}) async => null,
      saveLocalPlace: (relPath, place, {serial}) async {},
      deleteLocalPlace: (relPath, {serial}) async {},
      loadDeviceName: () async => 'Test Device',
      loadDeviceId: () async => 'device-test',
      keepScreenOn: wakelockEvents.add,
      paceEstimator: paceEstimator,
      loadManifest: (path, {serial}) async => twoChapterBook,
      loadChapter: (path, index, {serial}) async => _blocks(4),
      loadReadingState: (relPath, {serial}) async => const ReadingState(),
      saveReadingState:
          (
            relPath, {
            serial,
            required locator,
            required progress,
            deviceName,
          }) async => const ReadingState(),
      // Only hands-free reading holds the screen in these tests.
      loadReaderSettings: () =>
          (storedSettings ?? const ReaderSettings(keepScreenOn: false))
              .copyWith(readingMode: mode),
      saveReaderSettings: (settings) async => keptSettings?.add(settings),
      listBooks: (sort, filters) async => const [],
      loadFont: (font, {regularOnly = false}) async {},
    );

    test(
      'computes turn duration for a page of N words and clamps short pages',
      () {
        expect(
          BookReaderController.turnDurationForWords(
            wordCount: 100,
            wordsPerMinute: 200,
          ),
          const Duration(seconds: 30),
        );
        expect(
          BookReaderController.turnDurationForWords(
            wordCount: 250,
            wordsPerMinute: 250,
          ),
          const Duration(seconds: 60),
        );
        expect(
          BookReaderController.turnDurationForWords(
            wordCount: 50,
            wordsPerMinute: 300,
          ),
          const Duration(seconds: 10),
        );
        expect(
          BookReaderController.turnDurationForWords(
            wordCount: 0,
            wordsPerMinute: 250,
          ),
          BookReaderConfig.minAutoAdvanceTurnDuration,
        );
        expect(
          BookReaderController.turnDurationForWords(
            wordCount: 2,
            wordsPerMinute: 600,
          ),
          BookReaderConfig.minAutoAdvanceTurnDuration,
        );
      },
    );

    testWidgets('starts from measured ReadingPaceEstimator pace when enough '
        'samples exist, otherwise default WPM', (tester) async {
      var now = DateTime(2026, 12, 17, 20, 0);
      final wakelock = <bool>[];
      final fakeView = _FakeView();

      final withoutPace = makeReader(
        clock: () => now,
        wakelockEvents: wakelock,
        fakeView: fakeView,
      );
      addTearDown(withoutPace.dispose);
      await withoutPace.load();
      expect(
        withoutPace.autoAdvanceWpm,
        BookReaderConfig.defaultAutoAdvanceWpm,
      );

      // Seed 3 active samples at 1800 cpm (= 300 wpm at 6 chars/word).
      final estimator = ReadingPaceEstimator();
      for (var i = 0; i < BookReaderConfig.paceMinSamples; i++) {
        estimator.recordAdvance(
          charactersRead: 900,
          elapsed: const Duration(seconds: 30),
        );
      }
      final withPace = makeReader(
        clock: () => now,
        wakelockEvents: wakelock,
        fakeView: fakeView,
        paceEstimator: estimator,
      );
      addTearDown(withPace.dispose);
      await withPace.load();
      withPace.startAutoAdvance();
      expect(withPace.autoAdvanceWpm, 300);
      withPace.stopAutoAdvance();
    });

    testWidgets('paged mode turns after page word duration, supports pause '
        'and resume, and manages wakelock', (tester) async {
      var now = DateTime(2026, 12, 17, 20, 0);
      final wakelock = <bool>[];
      late BookReaderController reader;
      final fakeView = _FakeView(
        onNextPage: () {
          // Simulate landing on page 1 (200 words) of chapter 0.
          reader.updatePageMetrics(
            const BookPageMetrics(
              chapter: 0,
              pageInChapter: 1,
              chapterPageCount: 2,
              chapterComplete: true,
              currentPageWords: 200,
            ),
          );
        },
      );
      reader = makeReader(
        clock: () => now,
        wakelockEvents: wakelock,
        fakeView: fakeView,
      );
      addTearDown(reader.dispose);
      await reader.load();

      // Page 0 has 125 words; at 250 WPM -> 30 seconds.
      reader.updatePageMetrics(
        const BookPageMetrics(
          chapter: 0,
          pageInChapter: 0,
          chapterPageCount: 2,
          chapterComplete: true,
          currentPageWords: 125,
        ),
      );
      reader.startAutoAdvance();
      expect(reader.autoAdvanceRunning, isTrue);
      expect(reader.autoAdvanceTurnDuration, const Duration(seconds: 30));
      expect(wakelock, [true]);

      // Advance 15 seconds -> 50% progress, no turn yet.
      now = now.add(const Duration(seconds: 15));
      await tester.pump(BookReaderConfig.autoAdvanceTickInterval);
      expect(reader.autoAdvanceProgress, closeTo(0.5, 0.01));
      expect(fakeView.nextPages, 0);

      // Pause releases wakelock and freezes countdown even as clock moves.
      reader.pauseAutoAdvance();
      expect(reader.autoAdvancePaused, isTrue);
      expect(wakelock, [true, false]);
      now = now.add(const Duration(minutes: 2));
      await tester.pump(const Duration(seconds: 5));
      expect(reader.autoAdvanceProgress, closeTo(0.5, 0.01));
      expect(fakeView.nextPages, 0);

      // Resume re-acquires wakelock and finishes the remaining 15 seconds.
      reader.resumeAutoAdvance();
      expect(reader.autoAdvanceRunning, isTrue);
      expect(wakelock, [true, false, true]);

      now = now.add(const Duration(seconds: 15));
      await tester.pump(BookReaderConfig.autoAdvanceTickInterval);
      expect(fakeView.nextPages, 1);
      // Now on page 1 (200 words at 250 WPM = 48s), countdown reset to 0.
      expect(reader.autoAdvanceTurnDuration, const Duration(seconds: 48));
      expect(reader.autoAdvanceProgress, 0);

      reader.stopAutoAdvance();
      expect(reader.autoAdvanceActive, isFalse);
      expect(wakelock, [true, false, true, false]);
    });

    testWidgets('faster and slower step speed, clamp bounds, and preserve '
        'countdown progress', (tester) async {
      var now = DateTime(2026, 12, 17, 20, 0);
      final wakelock = <bool>[];
      final fakeView = _FakeView();
      final reader = makeReader(
        clock: () => now,
        wakelockEvents: wakelock,
        fakeView: fakeView,
      );
      addTearDown(reader.dispose);
      await reader.load();
      reader.updatePageMetrics(
        const BookPageMetrics(
          chapter: 0,
          pageInChapter: 0,
          chapterPageCount: 3,
          chapterComplete: true,
          currentPageWords: 250,
        ),
      );

      reader.startAutoAdvance();
      expect(reader.autoAdvanceWpm, 250);
      expect(reader.autoAdvanceTurnDuration, const Duration(seconds: 60));

      // Move to 50% through the page (30s of 60s).
      now = now.add(const Duration(seconds: 30));
      await tester.pump(BookReaderConfig.autoAdvanceTickInterval);
      expect(reader.autoAdvanceProgress, closeTo(0.5, 0.01));

      // Faster steps by autoAdvanceWpmStep and keeps 50% progress.
      reader.fasterAutoAdvance();
      expect(
        reader.autoAdvanceWpm,
        BookReaderConfig.defaultAutoAdvanceWpm +
            BookReaderConfig.autoAdvanceWpmStep,
      );
      expect(reader.autoAdvanceProgress, closeTo(0.5, 0.01));

      // Slower returns to default.
      reader.slowerAutoAdvance();
      expect(reader.autoAdvanceWpm, BookReaderConfig.defaultAutoAdvanceWpm);

      // Clamp at lower and upper bounds.
      for (var i = 0; i < 40; i++) {
        reader.slowerAutoAdvance();
      }
      expect(reader.autoAdvanceWpm, BookReaderConfig.minAutoAdvanceWpm);
      expect(reader.canSlowDownAutoAdvance, isFalse);

      for (var i = 0; i < 50; i++) {
        reader.fasterAutoAdvance();
      }
      expect(reader.autoAdvanceWpm, BookReaderConfig.maxAutoAdvanceWpm);
      expect(reader.canSpeedUpAutoAdvance, isFalse);

      reader.stopAutoAdvance();
    });

    testWidgets('stops at chapter end when enabled, crosses when disabled, '
        'and always stops at book end', (tester) async {
      var now = DateTime(2026, 12, 17, 20, 0);
      final wakelock = <bool>[];
      final kept = <ReaderSettings?>[];
      final fakeView = _FakeView();
      final reader = makeReader(
        clock: () => now,
        wakelockEvents: wakelock,
        fakeView: fakeView,
        keptSettings: kept,
      );
      addTearDown(reader.dispose);
      await reader.load();

      // Enable stopAtChapterEnd and sit on the last page of chapter 0.
      reader.setStopAtChapterEnd(true);
      expect(kept.last?.stopAtChapterEnd, isTrue);
      reader.updatePageMetrics(
        const BookPageMetrics(
          chapter: 0,
          pageInChapter: 1,
          chapterPageCount: 2,
          chapterComplete: true,
          currentPageWords: 125,
        ),
      );
      reader.startAutoAdvance();

      now = now.add(const Duration(seconds: 30));
      await tester.pump(BookReaderConfig.autoAdvanceTickInterval);
      expect(fakeView.nextPages, 0);
      expect(reader.autoAdvanceActive, isFalse);
      expect(wakelock.last, isFalse);

      // Disable stopAtChapterEnd -> crosses from chapter 0 into chapter 1.
      reader.setStopAtChapterEnd(false);
      reader.startAutoAdvance();
      now = now.add(const Duration(seconds: 30));
      await tester.pump(BookReaderConfig.autoAdvanceTickInterval);
      expect(fakeView.nextPages, 1);
      expect(reader.autoAdvanceRunning, isTrue);

      // Move to the last page of the final chapter (chapter 1 of 2) ->
      // ALWAYS stops at book end even with stopAtChapterEnd false.
      reader.updatePageMetrics(
        const BookPageMetrics(
          chapter: 1,
          pageInChapter: 1,
          chapterPageCount: 2,
          chapterComplete: true,
          currentPageWords: 125,
        ),
      );
      now = now.add(const Duration(seconds: 30));
      await tester.pump(BookReaderConfig.autoAdvanceTickInterval);
      expect(fakeView.nextPages, 1, reason: 'never turns past book end');
      expect(reader.autoAdvanceActive, isFalse);
      expect(wakelock.last, isFalse);
    });

    testWidgets('scrolling mode glides smoothly and steps one line at a time '
        'under reduced motion, stopping on boundaries', (tester) async {
      var now = DateTime(2026, 12, 17, 20, 0);
      final wakelock = <bool>[];
      var nextStatus = BookScrollStepStatus.scrolled;
      final fakeView = _FakeView(onScrollBy: (_) => nextStatus);
      final reader = makeReader(
        clock: () => now,
        wakelockEvents: wakelock,
        fakeView: fakeView,
        mode: BookReadingMode.scrolling,
      );
      addTearDown(reader.dispose);
      await reader.load();

      // Normal motion: smooth continuous scroll deltas.
      reader.startAutoAdvance();
      final expectedPxPerSec = reader.scrollPixelsPerSecondFor(
        reader.autoAdvanceWpm,
      );
      now = now.add(const Duration(milliseconds: 500));
      await tester.pump(BookReaderConfig.autoAdvanceTickInterval);
      expect(fakeView.scrollDeltas, hasLength(1));
      expect(
        fakeView.scrollDeltas.single,
        closeTo(expectedPxPerSec * 0.5, 0.1),
      );

      // Reduced motion: no gliding until a full line has elapsed, then jumps
      // by exactly one scrollLineHeight.
      reader.stopAutoAdvance();
      fakeView.scrollDeltas.clear();
      reader.setReducedMotion(true);
      reader.startAutoAdvance();

      final lineHeight = reader.scrollLineHeight;
      final secondsPerLine = lineHeight / expectedPxPerSec;

      // Half a line elapsed -> zero scroll calls.
      now = now.add(Duration(milliseconds: (secondsPerLine * 500).floor()));
      await tester.pump(BookReaderConfig.autoAdvanceTickInterval);
      expect(fakeView.scrollDeltas, isEmpty);

      // Complete the full line -> steps exactly one line height.
      now = now.add(Duration(milliseconds: (secondsPerLine * 550).ceil()));
      await tester.pump(BookReaderConfig.autoAdvanceTickInterval);
      expect(fakeView.scrollDeltas, hasLength(1));
      expect(fakeView.scrollDeltas.single, closeTo(lineHeight, 0.01));

      // Chapter end stops scrolling when stopAtChapterEnd is on.
      reader.setStopAtChapterEnd(true);
      nextStatus = BookScrollStepStatus.reachedChapterEnd;
      now = now.add(Duration(milliseconds: (secondsPerLine * 1100).ceil()));
      await tester.pump(BookReaderConfig.autoAdvanceTickInterval);
      expect(reader.autoAdvanceActive, isFalse);

      // Book end always stops scrolling even when stopAtChapterEnd is off.
      reader.setStopAtChapterEnd(false);
      nextStatus = BookScrollStepStatus.reachedBookEnd;
      reader.startAutoAdvance();
      now = now.add(Duration(milliseconds: (secondsPerLine * 1100).ceil()));
      await tester.pump(BookReaderConfig.autoAdvanceTickInterval);
      expect(reader.autoAdvanceActive, isFalse);
      expect(wakelock.last, isFalse);
    });

    testWidgets('dispose releases wakelock if auto-advance is still running', (
      tester,
    ) async {
      final now = DateTime(2026, 12, 17, 20, 0);
      final wakelock = <bool>[];
      final fakeView = _FakeView();
      final reader = makeReader(
        clock: () => now,
        wakelockEvents: wakelock,
        fakeView: fakeView,
      );
      await reader.load();

      reader.startAutoAdvance();
      expect(wakelock, [true]);

      reader.dispose();
      expect(wakelock, [true, false]);
    });
  });

  group('page-turning choices (#4864)', () {
    const book = BookManifest(title: 'Kidnapped', chapterSizes: [2000, 2000]);

    BookReaderController makeReader({
      ReaderSettings? stored,
      List<bool>? wakelock,
      List<List<DeviceOrientation>>? orientations,
      List<ReaderSettings?>? kept,
      _FakeView? view,
      bool canLockRotation = true,
      bool hasVolumeKeys = true,
    }) => BookReaderController(
      path: 'books/kidnapped.epub',
      view: view ?? _FakeView(),
      onReachable: const Stream<void>.empty(),
      loadLocalPlace: (relPath, {serial}) async => null,
      saveLocalPlace: (relPath, place, {serial}) async {},
      deleteLocalPlace: (relPath, {serial}) async {},
      loadDeviceName: () async => 'Test Device',
      loadDeviceId: () async => 'device-test',
      keepScreenOn: (on) => wakelock?.add(on),
      setOrientations: (list) async => orientations?.add(list),
      canLockRotation: canLockRotation,
      hasVolumeKeys: hasVolumeKeys,
      loadManifest: (path, {serial}) async => book,
      loadChapter: (path, index, {serial}) async => _blocks(4),
      loadReadingState: (relPath, {serial}) async => const ReadingState(),
      saveReadingState:
          (
            relPath, {
            serial,
            required locator,
            required progress,
            deviceName,
          }) async => const ReadingState(),
      loadReaderSettings: () => stored,
      saveReaderSettings: (settings) async => kept?.add(settings),
      listBooks: (sort, filters) async => const [],
      loadFont: (font, {regularOnly = false}) async {},
    );

    testWidgets('the screen stays on from opening, renews on each page turn, '
        'lets go after the idle timeout, and is released on close', (
      tester,
    ) async {
      final wakelock = <bool>[];
      final reader = makeReader(wakelock: wakelock);
      expect(wakelock, isEmpty, reason: 'nothing until the book is open');
      await reader.load();
      expect(wakelock, [true]);

      // A page turn just before the timeout starts it over.
      await tester.pump(
        ReaderConfig.keepScreenOnIdleTimeout - const Duration(minutes: 1),
      );
      reader.savePosition(const BookLocator(chapter: 0, block: 2));
      await tester.pump(
        ReaderConfig.keepScreenOnIdleTimeout - const Duration(minutes: 1),
      );
      expect(wakelock, [true]);

      // Asleep with the book open: let go once the timeout passes.
      await tester.pump(const Duration(minutes: 1));
      expect(wakelock, [true, false]);

      // Reading again takes it back; a scroll counts too.
      reader.recordReadingActivity();
      expect(wakelock, [true, false, true]);

      reader.dispose();
      expect(wakelock, [true, false, true, false]);
      await tester.pump(ReaderConfig.keepScreenOnIdleTimeout);
      expect(wakelock, [true, false, true, false]);
    });

    testWidgets('with Keep the screen on off, only hands-free reading holds '
        'it', (tester) async {
      final wakelock = <bool>[];
      final reader = makeReader(
        wakelock: wakelock,
        stored: const ReaderSettings(keepScreenOn: false),
      );
      addTearDown(reader.dispose);
      await reader.load();
      reader.savePosition(const BookLocator(chapter: 0, block: 2));
      expect(wakelock, isEmpty);

      reader.setKeepScreenOn(true);
      expect(wakelock, [true]);
      reader.setKeepScreenOn(false);
      expect(wakelock, [true, false]);
    });

    test('switching to scrolling keeps the choice and stops hands-free '
        'reading', () async {
      final kept = <ReaderSettings?>[];
      final reader = makeReader(kept: kept);
      addTearDown(reader.dispose);
      await reader.load();
      reader.startAutoAdvance();
      expect(reader.autoAdvanceActive, isTrue);

      reader.setReadingMode(BookReadingMode.scrolling);
      expect(reader.readingMode, BookReadingMode.scrolling);
      expect(reader.autoAdvanceActive, isFalse);
      expect(kept.last?.readingMode, BookReadingMode.scrolling);

      reader.setTapLayout(ReaderTapLayout.leftHanded);
      reader.setPageAnimation(BookPageAnimation.none);
      expect(kept.last?.tapLayout, ReaderTapLayout.leftHanded);
      expect(kept.last?.pageAnimation, BookPageAnimation.none);

      reader.resetReaderSettings();
      expect(reader.readingMode, BookReadingMode.paged);
    });

    group('volume buttons', () {
      const down = KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.audioVolumeDown,
        logicalKey: LogicalKeyboardKey.audioVolumeDown,
        timeStamp: Duration.zero,
      );
      const up = KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.audioVolumeUp,
        logicalKey: LogicalKeyboardKey.audioVolumeUp,
        timeStamp: Duration.zero,
      );

      test('leave the volume alone until turned on', () async {
        final view = _FakeView();
        final reader = makeReader(view: view);
        addTearDown(reader.dispose);
        await reader.load();
        expect(reader.handleVolumeKey(down), isFalse);
        expect(view.nextPages, 0);
      });

      test('turn pages once on: down goes forward, up goes back, and a held '
          'button turns one page', () async {
        final view = _FakeView();
        final reader = makeReader(
          view: view,
          stored: const ReaderSettings(volumeKeysTurnPages: true),
        );
        addTearDown(reader.dispose);
        await reader.load();

        expect(reader.handleVolumeKey(down), isTrue);
        expect(
          reader.handleVolumeKey(
            const KeyRepeatEvent(
              physicalKey: PhysicalKeyboardKey.audioVolumeDown,
              logicalKey: LogicalKeyboardKey.audioVolumeDown,
              timeStamp: Duration.zero,
            ),
          ),
          isTrue,
        );
        expect(
          reader.handleVolumeKey(
            const KeyUpEvent(
              physicalKey: PhysicalKeyboardKey.audioVolumeDown,
              logicalKey: LogicalKeyboardKey.audioVolumeDown,
              timeStamp: Duration.zero,
            ),
          ),
          isTrue,
        );
        expect(view.nextPages, 1);
        expect(reader.handleVolumeKey(up), isTrue);
        expect(view.previousPages, 1);

        final space = KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.space,
          logicalKey: LogicalKeyboardKey.space,
          timeStamp: Duration.zero,
        );
        expect(reader.handleVolumeKey(space), isFalse);
      });

      test('do nothing in scrolling or where the device has none', () async {
        final view = _FakeView();
        final scrolling = makeReader(
          view: view,
          stored: const ReaderSettings(
            volumeKeysTurnPages: true,
            readingMode: BookReadingMode.scrolling,
          ),
        );
        addTearDown(scrolling.dispose);
        await scrolling.load();
        expect(scrolling.handleVolumeKey(down), isFalse);

        final noKeys = makeReader(
          view: view,
          hasVolumeKeys: false,
          stored: const ReaderSettings(volumeKeysTurnPages: true),
        );
        addTearDown(noKeys.dispose);
        await noKeys.load();
        expect(noKeys.handleVolumeKey(down), isFalse);
        expect(view.nextPages, 0);
      });
    });

    test('holds the screen one way while open and frees it on close', () async {
      final orientations = <List<DeviceOrientation>>[];
      final reader = makeReader(
        orientations: orientations,
        stored: const ReaderSettings(rotationLock: ReaderRotationLock.portrait),
      );
      await reader.load();
      expect(orientations, [
        [DeviceOrientation.portraitUp, DeviceOrientation.portraitDown],
      ]);

      reader.setRotationLock(ReaderRotationLock.landscape);
      expect(orientations.last, [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);

      reader.dispose();
      expect(orientations.last, isEmpty);
      expect(orientations, hasLength(3));
    });

    test('leaves the screen alone on a computer', () async {
      final orientations = <List<DeviceOrientation>>[];
      final reader = makeReader(
        orientations: orientations,
        canLockRotation: false,
        stored: const ReaderSettings(rotationLock: ReaderRotationLock.portrait),
      );
      await reader.load();
      reader.dispose();
      expect(orientations, isEmpty);
    });
  });

  group('reading ruler (#4913)', () {
    test('persists, restores, and resets reading ruler settings', () async {
      final saved = <ReaderSettings?>[];
      const storedRuler = ReadingRulerSettings(
        enabled: true,
        style: ReadingRulerStyle.dimmed,
        lines: 2,
        color: ReadingRulerColor.blue,
        strength: ReadingRulerStrength.strong,
      );
      final restored = BookReaderController(
        path: 'books/test.epub',
        onReachable: const Stream<void>.empty(),
        loadLocalPlace: (relPath, {serial}) async => null,
        saveLocalPlace: (relPath, place, {serial}) async {},
        deleteLocalPlace: (relPath, {serial}) async {},
        loadDeviceName: () async => 'Test Device',
        loadDeviceId: () async => 'device-test',
        loadManifest: (path, {serial}) async =>
            const BookManifest(title: 'Test', chapterSizes: [100]),
        loadChapter: (path, index, {serial}) async => const [],
        loadReadingState: (relPath, {serial}) async => const ReadingState(),
        saveReadingState:
            (
              relPath, {
              serial,
              required locator,
              required progress,
              deviceName,
            }) async => const ReadingState(),
        loadReaderSettings: () =>
            const ReaderSettings(readingRuler: storedRuler),
        saveReaderSettings: (settings) async => saved.add(settings),
        loadFont: (font, {regularOnly = false}) async {},
      );
      addTearDown(restored.dispose);
      expect(restored.readerSettings.readingRuler, storedRuler);

      const updated = ReadingRulerSettings(
        enabled: true,
        style: ReadingRulerStyle.tinted,
        lines: 3,
        color: ReadingRulerColor.pink,
        strength: ReadingRulerStrength.subtle,
      );
      restored.setReadingRuler(updated);
      expect(restored.readerSettings.readingRuler, updated);
      expect(saved.last?.readingRuler, updated);

      restored.resetReaderSettings();
      expect(restored.readerSettings.readingRuler, ReadingRulerSettings.off);
      expect(saved.last, isNull);
    });
  });

  group('reading tips (#4916)', () {
    test('shows once on first open, persists dismissal, stays hidden on next '
        'open, and reopens from the panel', () async {
      var storedSeen = false;
      final savedSeen = <bool>[];
      BookReaderController open() => BookReaderController(
        path: 'books/treasure-island.epub',
        onReachable: const Stream<void>.empty(),
        loadLocalPlace: (relPath, {serial}) async => null,
        saveLocalPlace: (relPath, place, {serial}) async {},
        deleteLocalPlace: (relPath, {serial}) async {},
        loadDeviceName: () async => 'Test Device',
        loadDeviceId: () async => 'device-test',
        loadManifest: (path, {serial}) async => manifest,
        loadChapter: (path, index, {serial}) async => _blocks(10),
        loadReadingState: (relPath, {serial}) async => const ReadingState(),
        saveReadingState:
            (
              relPath, {
              serial,
              required locator,
              required progress,
              deviceName,
            }) async => const ReadingState(),
        loadReaderTipsSeen: () => storedSeen,
        saveReaderTipsSeen: (seen) async {
          storedSeen = seen;
          savedSeen.add(seen);
        },
        loadFont: (font, {regularOnly = false}) async {},
      );

      final first = open();
      addTearDown(first.dispose);
      expect(first.tipsVisible, isFalse);

      await first.load();
      expect(first.tipsVisible, isTrue);

      first.dismissReadingTips();
      expect(first.tipsVisible, isFalse);
      expect(savedSeen, [true]);

      // Opening again does not show tips automatically.
      final second = open();
      addTearDown(second.dispose);
      await second.load();
      expect(second.tipsVisible, isFalse);

      // Show reading tips closes the Aa panel and displays the tips again.
      second.toggleSettings();
      expect(second.settingsOpen, isTrue);
      second.showReadingTips();
      expect(second.settingsOpen, isFalse);
      expect(second.tipsVisible, isTrue);
    });

    test(
      'does not show tips when loading fails or the book is refused',
      () async {
        final failed = BookReaderController(
          path: 'books/broken.epub',
          onReachable: const Stream<void>.empty(),
          loadLocalPlace: (relPath, {serial}) async => null,
          saveLocalPlace: (relPath, place, {serial}) async {},
          deleteLocalPlace: (relPath, {serial}) async {},
          loadDeviceName: () async => 'Test Device',
          loadDeviceId: () async => 'device-test',
          loadManifest: (path, {serial}) async => throw const ApiException(500),
          loadChapter: (path, index, {serial}) async => const [],
          loadReadingState: (relPath, {serial}) async => const ReadingState(),
          saveReadingState:
              (
                relPath, {
                serial,
                required locator,
                required progress,
                deviceName,
              }) async => const ReadingState(),
          loadReaderTipsSeen: () => false,
          saveReaderTipsSeen: (_) async {},
          loadFont: (font, {regularOnly = false}) async {},
        );
        addTearDown(failed.dispose);
        await failed.load();
        expect(failed.tipsVisible, isFalse);

        final refused = BookReaderController(
          path: 'books/locked.epub',
          onReachable: const Stream<void>.empty(),
          loadLocalPlace: (relPath, {serial}) async => null,
          saveLocalPlace: (relPath, place, {serial}) async {},
          deleteLocalPlace: (relPath, {serial}) async {},
          loadDeviceName: () async => 'Test Device',
          loadDeviceId: () async => 'device-test',
          loadManifest: (path, {serial}) async => const BookManifest(
            title: 'Locked',
            chapterSizes: [1],
            unreadable: BookRefusalCode.protected,
          ),
          loadChapter: (path, index, {serial}) async => const [],
          loadReadingState: (relPath, {serial}) async => const ReadingState(),
          saveReadingState:
              (
                relPath, {
                serial,
                required locator,
                required progress,
                deviceName,
              }) async => const ReadingState(),
          loadReaderTipsSeen: () => false,
          saveReaderTipsSeen: (_) async {},
          loadFont: (font, {regularOnly = false}) async {},
        );
        addTearDown(refused.dispose);
        await refused.load();
        expect(refused.tipsVisible, isFalse);
      },
    );
  });

  group('last page and finishing (#4978)', () {
    const threeChapters = BookManifest(
      title: 'Treasure Island',
      chapterSizes: [100, 300, 600],
    );

    test('reaching the last block of the last chapter computes and saves '
        'progress 1.0 and marks finished', () async {
      final reader = controller(book: threeChapters);
      addTearDown(reader.dispose);
      await reader.load();
      reader.keepChapters(2, 2);
      await pumpEventQueue();

      expect(reader.finished, isFalse);
      expect(
        reader.progressAt(const BookLocator(chapter: 2, block: 0)),
        closeTo(0.4, 0.001),
      );
      expect(reader.progressAt(const BookLocator(chapter: 2, block: 9)), 1.0);

      reader.savePosition(const BookLocator(chapter: 2, block: 9));
      await reader.flush();

      expect(saved, hasLength(1));
      expect(saved.single.progress, 1.0);
      expect(reader.finished, isTrue);
    });

    test(
      'reachEnd queues and saves progress 1.0 from the last chapter',
      () async {
        final reader = controller(book: threeChapters);
        addTearDown(reader.dispose);
        await reader.load();
        reader.keepChapters(2, 2);
        await pumpEventQueue();

        reader.savePosition(const BookLocator(chapter: 2, block: 1));
        reader.reachEnd();
        await reader.flush();

        expect(saved, hasLength(1));
        expect(
          ReadingState(locator: saved.single.locator).bookLocator,
          const BookLocator(chapter: 2, block: 1),
        );
        expect(saved.single.progress, 1.0);
        expect(reader.finished, isTrue);
      },
    );

    test(
      'opens already finished when the reading state says finished',
      () async {
        state = const ReadingState(finished: true, progress: 1.0);
        final reader = controller(book: threeChapters);
        addTearDown(reader.dispose);
        await reader.load();

        expect(reader.finished, isTrue);
      },
    );

    test('markFinished calls setFinished(book, finished: true) and marks '
        'finished', () async {
      final reader = controller(book: threeChapters);
      addTearDown(reader.dispose);
      await reader.load();
      expect(reader.finished, isFalse);

      await reader.markFinished();

      expect(finishedCalls, hasLength(1));
      expect(finishedCalls.single.book.path, 'books/treasure-island.epub');
      expect(finishedCalls.single.book.deviceSerial, '');
      expect(finishedCalls.single.finished, isTrue);
      expect(reader.finished, isTrue);
      expect(reader.isMarkingFinished, isFalse);

      // Calling again once already finished is a no-op.
      await reader.markFinished();
      expect(finishedCalls, hasLength(1));
    });

    test('markFinished rethrows on failure and keeps finished false', () async {
      finishError = const ApiException(500);
      final reader = controller(book: threeChapters);
      addTearDown(reader.dispose);
      await reader.load();

      await expectLater(reader.markFinished(), throwsA(isA<ApiException>()));
      expect(reader.finished, isFalse);
      expect(reader.isMarkingFinished, isFalse);
    });
  });

  test(
    'wires active reading time tracking across load, activity, pause, and dispose',
    () async {
      var trackerClock = DateTime(2026, 12, 16, 18, 0, 0);
      final recorded = <int>[];
      final tracker = ReadingTimeTracker(
        relPath: 'books/treasure-island.epub',
        title: () => 'Treasure Island',
        now: () => trackerClock,
        batchInterval: Duration.zero,
        persistPending: false,
        loadHistoryEnabled: () async => true,
        recordTime:
            (
              relPath, {
              serial,
              required day,
              required seconds,
              title = '',
            }) async {
              recorded.add(seconds);
              return RecordedReadingTime(
                day: day,
                relPath: relPath,
                title: title,
                addedSeconds: seconds,
                bookSeconds: seconds,
                daySeconds: seconds,
              );
            },
      );
      final reader = BookReaderController(
        path: 'books/treasure-island.epub',
        loadManifest: (path, {serial}) async => manifest,
        loadChapter: (path, index, {serial}) async => _blocks(2),
        loadReadingState: (relPath, {serial}) async => const ReadingState(),
        saveReadingState:
            (
              relPath, {
              serial,
              required locator,
              required progress,
              deviceName,
            }) async => const ReadingState(),
        loadLocalPlace: (relPath, {serial}) async => null,
        saveLocalPlace: (relPath, place, {serial}) async {},
        deleteLocalPlace: (relPath, {serial}) async {},
        loadDeviceName: () async => 'Test tablet',
        loadDeviceId: () async => 'device-test',
        onReachable: reachable.stream,
        readingTime: tracker,
      );

      await reader.load();
      await pumpEventQueue();

      trackerClock = trackerClock.add(const Duration(seconds: 35));
      reader.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await pumpEventQueue();
      expect(recorded, [35]);

      // Time while paused is ignored; resuming and closing flushes active time.
      trackerClock = trackerClock.add(const Duration(minutes: 3));
      reader.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      trackerClock = trackerClock.add(const Duration(seconds: 20));
      reader.recordReadingActivity();
      reader.dispose();
      await pumpEventQueue();
      expect(recorded, [35, 20]);
    },
  );
}

/// Records the jumps, page turns, and scroll steps the controller asks of the
/// view.
class _FakeView extends QuarkBookViewController {
  _FakeView({this.onNextPage, this.onScrollBy});

  final void Function()? onNextPage;
  final BookScrollStepStatus Function(double pixels)? onScrollBy;

  final jumps = <BookLocator>[];
  final scrollDeltas = <double>[];
  int nextPages = 0;
  int previousPages = 0;

  @override
  void previousPage() => previousPages++;

  @override
  void jumpTo(BookLocator locator) => jumps.add(locator);

  @override
  void nextPage() {
    nextPages++;
    onNextPage?.call();
  }

  @override
  BookScrollStepStatus scrollBy(double deltaPixels) {
    scrollDeltas.add(deltaPixels);
    return onScrollBy?.call(deltaPixels) ?? BookScrollStepStatus.scrolled;
  }
}
