import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/calendar_link_controller.dart';
import 'package:quark/models/calendar_link.dart';

/// The Sync dialog's calendar link (#4872): the "Last read" wording, the new
/// link an account with a stopped one gets on opening, and what making and
/// turning off leave behind.
void main() {
  final now = DateTime.utc(2026, 12, 15, 12);
  const made = CalendarLink(
    enabled: true,
    url: 'https://q/ical?calendarKey=a.b',
  );

  CalendarLinkController controller(CalendarLink loaded, List<String> calls) =>
      CalendarLinkController(
        load: () async => loaded,
        make: () async {
          calls.add('make');
          return made;
        },
        turnOff: () async => calls.add('off'),
        clock: () => now,
      );

  test('words when the link was last read', () async {
    final c = controller(
      CalendarLink(
        enabled: true,
        lastUsedAt: now.subtract(const Duration(hours: 2)),
      ),
      [],
    );
    expect(c.lastRead, isNull);
    await c.load();
    expect(c.lastRead, 'Last read 2 hours ago');

    final never = controller(const CalendarLink(enabled: true), []);
    await never.load();
    expect(never.lastRead, 'Never used');

    final off = controller(const CalendarLink(), []);
    await off.load();
    expect(off.lastRead, isNull);
  });

  test('an account whose old link stopped gets a new one on load', () async {
    final calls = <String>[];
    final c = controller(const CalendarLink(changed: true), calls);
    await c.load();
    expect(calls, ['make']);
    expect(c.changed, isTrue);
    expect(c.link?.url, made.url);

    await c.make();
    expect(c.changed, isFalse, reason: 'a link made by hand is not news');
  });

  test('a link that is off is not made until asked', () async {
    final calls = <String>[];
    final c = controller(const CalendarLink(), calls);
    await c.load();
    expect(calls, isEmpty);
    expect(c.link?.enabled, isFalse);
  });

  test('turning off forgets the link, and a failure still ends busy', () async {
    final calls = <String>[];
    final c = controller(const CalendarLink(enabled: true), calls);
    await c.load();
    await c.turnOff();
    expect(calls, ['off']);
    expect(c.link?.enabled, isFalse);

    final failing = CalendarLinkController(
      load: () async => const CalendarLink(),
      make: () async => throw Exception('boom'),
      turnOff: () async {},
    );
    await failing.load();
    await expectLater(failing.make(), throwsException);
    expect(failing.busy, isFalse);
  });

  test('a load that fails keeps the error', () async {
    final c = CalendarLinkController(
      load: () async => throw Exception('down'),
      make: () async => made,
      turnOff: () async {},
    );
    await c.load();
    expect(c.isLoading, isFalse);
    expect(c.error, isA<Exception>());
  });
}
