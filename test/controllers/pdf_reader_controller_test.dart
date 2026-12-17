import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/pdf_reader_controller.dart';
import 'package:quark/models/pdf_locator.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/utils/error_text.dart';

/// The PDF reader's place (#4902): where a PDF opens, the note that it
/// opened where another device left off, and saving the place as the reader
/// reads and when they close it.
void main() {
  late List<({String path, String? serial, String locator, double progress})>
  saved;
  late ReadingState state;
  late Object? loadError;
  late String deviceName;

  setUp(() {
    saved = [];
    state = const ReadingState();
    loadError = null;
    deviceName = 'Kitchen tablet';
  });

  PdfReaderController controller({
    Duration saveDelay = const Duration(milliseconds: 5),
    bool saveFails = false,
  }) => PdfReaderController(
    path: 'papers/report.pdf',
    serial: 'disk-2',
    saveDelay: saveDelay,
    loadReadingState: (relPath, {serial}) async {
      if (loadError case final error?) throw error;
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
          if (saveFails) throw ApiException(503, 'save');
          saved.add((
            path: relPath,
            serial: serial,
            locator: locator,
            progress: progress,
          ));
          return ReadingState(locator: locator, progress: progress);
        },
    loadDeviceName: () async => deviceName,
  );

  group('resume', () {
    test('opens at the saved page and place on it', () async {
      state = const ReadingState(
        locator: '{"page":12,"y":0.4}',
        progress: 0.3,
        deviceName: 'Kitchen tablet',
      );
      final reader = controller();
      expect(reader.isLoading, isTrue);
      await reader.load();
      expect(reader.isLoading, isFalse);
      expect(reader.startLocator, const PdfLocator(page: 12, offset: 0.4));
      reader.dispose();
    });

    test(
      'a PDF never opened, or a place it cannot read, opens at the start',
      () async {
        for (final locator in [
          '',
          '{"chapter":3,"block":1,"offset":0}',
          'not json',
          '{"page":0}',
        ]) {
          state = ReadingState(locator: locator);
          final reader = controller();
          await reader.load();
          expect(reader.startLocator, isNull, reason: locator);
          reader.dispose();
        }
      },
    );

    test('a place the Quark cannot give opens at the start', () async {
      loadError = ApiException(500, 'load');
      final reader = controller();
      await reader.load();
      expect(reader.isLoading, isFalse);
      expect(reader.startLocator, isNull);
      reader.dispose();
    });
  });

  group('the other-device notice', () {
    test('says which device the place came from', () async {
      state = const ReadingState(
        locator: '{"page":5,"y":0}',
        deviceName: 'Chrome on macOS',
      );
      final reader = controller();
      await reader.load();
      expect(
        reader.resumeNotice,
        'Picked up where you left off on Chrome on macOS',
      );
      reader.dismissNotice();
      expect(reader.resumeNotice, isNull);
      reader.dispose();
    });

    test('says nothing when this device saved the place', () async {
      state = const ReadingState(
        locator: '{"page":5,"y":0}',
        deviceName: 'Kitchen tablet',
      );
      final reader = controller();
      await reader.load();
      expect(reader.resumeNotice, isNull);
      reader.dispose();
    });

    test('says nothing with no place, or no name on either side', () async {
      for (final (locator, savedOn, here) in [
        ('', 'Chrome on macOS', 'Kitchen tablet'),
        ('{"page":5}', '', 'Kitchen tablet'),
        ('{"page":5}', 'Chrome on macOS', ''),
      ]) {
        state = ReadingState(locator: locator, deviceName: savedOn);
        deviceName = here;
        final reader = controller();
        await reader.load();
        expect(reader.resumeNotice, isNull, reason: '$locator $savedOn $here');
        reader.dispose();
      }
    });

    test('goes once the reader turns the page', () async {
      state = const ReadingState(
        locator: '{"page":5,"y":0}',
        deviceName: 'Chrome on macOS',
      );
      final reader = controller();
      await reader.load();
      reader.showPlace(const PdfLocator(page: 5), 20);
      expect(reader.resumeNotice, isNotNull);
      reader.showPlace(const PdfLocator(page: 5, offset: 0.5), 20);
      expect(reader.resumeNotice, isNotNull);
      reader.showPlace(const PdfLocator(page: 6), 20);
      expect(reader.resumeNotice, isNull);
      reader.dispose();
    });
  });

  group('saving', () {
    test('saves the place once the reader rests on it', () async {
      final reader = controller();
      await reader.load();
      reader.showPlace(const PdfLocator(page: 2), 10);
      reader.showPlace(const PdfLocator(page: 3, offset: 0.25), 10);
      expect(saved, isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(saved, [
        (
          path: 'papers/report.pdf',
          serial: 'disk-2',
          locator: '{"page":3,"y":0.25}',
          progress: 0.3,
        ),
      ]);
      reader.dispose();
    });

    test('closing saves a place still waiting', () async {
      final reader = controller(saveDelay: const Duration(hours: 1));
      await reader.load();
      reader.showPlace(const PdfLocator(page: 10, offset: 0.5), 10);
      reader.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(saved.single.locator, '{"page":10,"y":0.5}');
      // The last page is the whole PDF read.
      expect(saved.single.progress, 1.0);
    });

    test('does not save the place it opened at again', () async {
      state = const ReadingState(locator: '{"page":4,"y":0.5}');
      final reader = controller(saveDelay: const Duration(hours: 1));
      await reader.load();
      reader.showPlace(const PdfLocator(page: 4, offset: 0.5), 10);
      reader.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(saved, isEmpty);
    });

    test('a save that fails is dropped without an error', () async {
      final reader = controller(saveFails: true);
      await reader.load();
      reader.showPlace(const PdfLocator(page: 2), 10);
      await expectLater(reader.flush(), completes);
      reader.dispose();
    });
  });

  group('the scrubber', () {
    test('marks each page and finds the page along it', () async {
      final reader = controller();
      await reader.load();
      reader.showPlace(const PdfLocator(page: 3), 4);
      expect(reader.pageStarts, [0, 0.25, 0.5, 0.75]);
      expect(reader.pageNames, ['Page 1', 'Page 2', 'Page 3', 'Page 4']);
      expect(reader.scrubberPosition, 0.5);
      expect(reader.pageAt(0), 1);
      expect(reader.pageAt(0.6), 3);
      expect(reader.pageAt(1), 4);
      reader.dispose();
    });
  });

  test('the locator reads what it writes', () {
    const place = PdfLocator(page: 7, offset: 0.33333);
    expect(place.encode(), '{"page":7,"y":0.333}');
    expect(
      ReadingState(locator: place.encode()).pdfLocator,
      const PdfLocator(page: 7, offset: 0.333),
    );
  });
}
