import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/local_reading_place.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark/services/reading_place_store.dart';
import 'package:quark_widgets/quark_widgets.dart' show BookLocator;
import 'package:shared_preferences/shared_preferences.dart';

/// Device-local reading-place cache backed by `SharedPreferences` (#4849).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  LocalReadingPlace sample({
    int chapter = 1,
    int block = 2,
    bool pendingSync = true,
    String deviceName = 'Pixel 8',
    DateTime? updatedAt,
  }) => LocalReadingPlace(
    locator: ReadingState.encodeBookLocator(
      BookLocator(chapter: chapter, block: block),
    ),
    progress: 0.25,
    updatedAt: updatedAt ?? DateTime.utc(2026, 12, 16, 10),
    deviceId: 'device-1',
    deviceName: deviceName,
    pendingSync: pendingSync,
  );

  test('writes, reads, and deletes one book place', () async {
    final place = sample();
    await ReadingPlaceStore.write(
      'books/dune.epub',
      place,
      scope: 'https://home.quark\u0000alice',
    );

    final loaded = await ReadingPlaceStore.read(
      '/books/dune.epub/',
      scope: 'https://home.quark\u0000alice',
    );
    expect(loaded, place);

    await ReadingPlaceStore.delete(
      'books/dune.epub',
      scope: 'https://home.quark\u0000alice',
    );
    expect(
      await ReadingPlaceStore.read(
        'books/dune.epub',
        scope: 'https://home.quark\u0000alice',
      ),
      isNull,
    );
  });

  // Test files share a process, so a write from one is behind the next one's (#5770).
  testWidgets('a finished write does not hold up one under a fake clock', (
    tester,
  ) async {
    const host = 'https://home.quark';
    final prefs = await SharedPreferences.getInstance();
    await tester.runAsync(
      () => ReadingPlaceStore.clearScope(host: host, prefs: prefs),
    );
    await ReadingPlaceStore.clearScope(host: host, prefs: prefs);
  }, timeout: const Timeout(Duration(seconds: 10)));

  test('isolates entries across accounts, hosts, and drive serials', () async {
    final a = sample(chapter: 1);
    final b = sample(chapter: 2);
    final c = sample(chapter: 3);

    await ReadingPlaceStore.write(
      'books/dune.epub',
      a,
      scope: 'https://home.quark\u0000alice',
    );
    await ReadingPlaceStore.write(
      'books/dune.epub',
      b,
      scope: 'https://home.quark\u0000bob',
    );
    await ReadingPlaceStore.write(
      'books/dune.epub',
      c,
      serial: 'USB1',
      scope: 'https://home.quark\u0000alice',
    );

    expect(
      await ReadingPlaceStore.read(
        'books/dune.epub',
        scope: 'https://home.quark\u0000alice',
      ),
      a,
    );
    expect(
      await ReadingPlaceStore.read(
        'books/dune.epub',
        scope: 'https://home.quark\u0000bob',
      ),
      b,
    );
    expect(
      await ReadingPlaceStore.read(
        'books/dune.epub',
        serial: 'USB1',
        scope: 'https://home.quark\u0000alice',
      ),
      c,
    );
  });

  test('generates and persists a stable deviceId', () async {
    final first = await ReadingPlaceStore.deviceId();
    final second = await ReadingPlaceStore.deviceId();
    expect(first, isNotEmpty);
    expect(second, first);
  });

  test('recovers cleanly from corrupt storage', () async {
    SharedPreferences.setMockInitialValues({
      ReadingPlaceStore.prefsKey: '{not valid json',
    });

    expect(
      await ReadingPlaceStore.read(
        'books/dune.epub',
        scope: 'https://home.quark\u0000alice',
      ),
      isNull,
    );

    final place = sample();
    await ReadingPlaceStore.write(
      'books/dune.epub',
      place,
      scope: 'https://home.quark\u0000alice',
    );
    expect(
      await ReadingPlaceStore.read(
        'books/dune.epub',
        scope: 'https://home.quark\u0000alice',
      ),
      place,
    );
  });
}
