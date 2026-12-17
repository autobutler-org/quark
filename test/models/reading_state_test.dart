import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/local_reading_place.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark_widgets/quark_widgets.dart' show BookLocator;

/// Reading state and device-local reading place JSON parsing (#4847, #4849).
void main() {
  group('ReadingState', () {
    test('reads a full stored state including deviceName and timestamps', () {
      final state = ReadingState.fromJson(const {
        'locator': '{"chapter":3,"block":12,"offset":40}',
        'progress': 0.42,
        'finished': false,
        'deviceName': "Dana's iPad",
        'startedAt': '2026-12-15T08:00:00Z',
        'updatedAt': '2026-12-16T09:30:00Z',
      });

      expect(
        state.bookLocator,
        const BookLocator(chapter: 3, block: 12, offset: 40),
      );
      expect(state.progress, 0.42);
      expect(state.finished, isFalse);
      expect(state.deviceName, "Dana's iPad");
      expect(state.startedAt, DateTime.utc(2026, 12, 15, 8));
      expect(state.finishedAt, isNull);
      expect(state.updatedAt, DateTime.utc(2026, 12, 16, 9, 30));
    });

    test('reads the zero state when nothing is stored', () {
      final state = ReadingState.fromJson(const {
        'locator': '',
        'progress': 0,
        'finished': false,
        'deviceName': '',
      });

      expect(state.bookLocator, isNull);
      expect(state.progress, 0);
      expect(state.finished, isFalse);
      expect(state.deviceName, '');
      expect(state.startedAt, isNull);
      expect(state.finishedAt, isNull);
      expect(state.updatedAt, isNull);
    });

    test('round-trips BookLocator and ignores unreadable locators', () {
      const locator = BookLocator(chapter: 4, block: 7, offset: 15);
      final encoded = ReadingState.encodeBookLocator(locator);
      expect(ReadingState(locator: encoded).bookLocator, locator);

      for (final bad in ['', 'not-json', '[]', '{"chapter":-1}', '{}']) {
        expect(ReadingState(locator: bad).bookLocator, isNull, reason: bad);
      }
    });
  });

  group('LocalReadingPlace', () {
    test('round-trips JSON and preserves all fields', () {
      final place = LocalReadingPlace(
        locator: ReadingState.encodeBookLocator(
          const BookLocator(chapter: 2, block: 5, offset: 1),
        ),
        progress: 0.35,
        updatedAt: DateTime.utc(2026, 12, 16, 12, 0, 5),
        deviceId: 'dev-abc123',
        deviceName: 'Pixel 8',
        pendingSync: true,
      );

      final decoded = LocalReadingPlace.fromJson(place.toJson());
      expect(decoded, place);
      expect(
        decoded!.bookLocator,
        const BookLocator(chapter: 2, block: 5, offset: 1),
      );
    });

    test('returns null for missing required fields', () {
      expect(LocalReadingPlace.fromJson(const {}), isNull);
      expect(LocalReadingPlace.fromJson(const {'locator': '{}'}), isNull);
      expect(
        LocalReadingPlace.fromJson(const {'updatedAt': '2026-12-16T00:00:00Z'}),
        isNull,
      );
    });
  });
}
