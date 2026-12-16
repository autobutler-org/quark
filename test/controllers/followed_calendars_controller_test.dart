import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/followed_calendars_controller.dart';
import 'package:quark/models/followed_calendar.dart';
import 'package:quark/utils/error_text.dart';

/// The calendars the household follows, and which this account hides
/// (#4885), against fake service calls.
class _Quark {
  _Quark(this.calendars, {this.settings = const {}});

  List<FollowedCalendar> calendars;
  Map<String, dynamic> settings;
  final saves = <Map<String, dynamic>>[];
  final updates = <(int, String?, int?)>[];
  final removed = <int>[];
  Object? refuseFollow;
  Object? failSettings;
  int reloads = 0;

  FollowedCalendarsController controller() => FollowedCalendarsController(
    listFollowed: () async => calendars,
    followCalendar: (link, name, {colorIndex = 0}) async {
      if (refuseFollow != null) throw refuseFollow!;
      final added = FollowedCalendar(
        id: 9,
        name: name.isEmpty ? 'From $link' : name,
      );
      calendars = [...calendars, added];
      return added;
    },
    updateFollowed: (id, {name, colorIndex}) async {
      updates.add((id, name, colorIndex));
      final old = calendars.firstWhere((c) => c.id == id);
      return FollowedCalendar(
        id: id,
        name: name ?? old.name,
        colorIndex: colorIndex ?? old.colorIndex,
      );
    },
    unfollowCalendar: (id) async => removed.add(id),
    loadMySettings: () async => settings,
    updateMySettings: (change) async {
      if (failSettings != null) throw failSettings!;
      settings = change(settings);
      saves.add(settings);
      return settings;
    },
  )..onEventsChanged = () async => reloads++;
}

void main() {
  final school = FollowedCalendar(
    id: 3,
    name: 'School terms',
    colorIndex: 2,
    lastFetchedAt: DateTime(2026, 10, 8, 13),
  );
  const swim = FollowedCalendar(
    id: 4,
    name: 'Swim club',
    lastError: 'could not read that calendar',
  );

  test('loads the calendars and which this account hides', () async {
    final quark = _Quark(
      [school, swim],
      settings: {
        'themeColor': 'sky',
        'hiddenCalendars': [4],
      },
    );
    final c = quark.controller();
    await c.load();
    expect(c.isHidden(3), isFalse);
    expect(c.isHidden(4), isTrue);
    expect(c.items.map((i) => (i.id, i.visible, i.failing)), [
      (3, true, false),
      (4, false, true),
    ]);
    expect(c.items.first.lastUpdated, DateTime(2026, 10, 8, 13));
    expect(c.byId(3)?.name, 'School terms');
    expect(c.byId(1), isNull);
  });

  test('a list that will not load is the error', () async {
    final c = FollowedCalendarsController(
      listFollowed: () async => throw const ApiException(500),
      loadMySettings: () async => const {},
    );
    await c.load();
    expect(c.error, isA<ApiException>());
    expect(c.items, isEmpty);
  });

  test('a Quark without followed calendars is not an error', () async {
    final c = FollowedCalendarsController(
      listFollowed: () async => throw const ApiException(404),
      loadMySettings: () async => const {},
    );
    await c.load();
    expect(c.isAvailable, isFalse);
    expect(c.error, isNull);
  });

  test('hiding saves the id in the settings, keeping the rest', () async {
    final quark = _Quark([school, swim], settings: {'themeColor': 'sky'});
    final c = quark.controller();
    await c.load();
    await c.setVisible(3, false);
    expect(c.isHidden(3), isTrue);
    expect(quark.saves.last, {
      'themeColor': 'sky',
      'hiddenCalendars': [3],
    });

    await c.setVisible(3, true);
    expect(c.isHidden(3), isFalse);
    expect(quark.saves.last, {'themeColor': 'sky'});
  });

  test(
    'a hidden calendar no longer followed is dropped on the next save',
    () async {
      final quark = _Quark(
        [school],
        settings: {
          'hiddenCalendars': [42],
        },
      );
      final c = quark.controller();
      await c.load();
      await c.setVisible(3, false);
      expect(quark.saves.last['hiddenCalendars'], [3]);
    },
  );

  test('a hide that will not save puts it back and throws', () async {
    final quark = _Quark([school])..failSettings = const ApiException(500);
    final c = quark.controller();
    await c.load();
    await expectLater(c.setVisible(3, false), throwsA(isA<ApiException>()));
    expect(c.isHidden(3), isFalse);
  });

  test('following adds the calendar and reloads the events', () async {
    final quark = _Quark([school]);
    final c = quark.controller();
    await c.load();
    final pending = c.follow('https://club.example/cal', 'Archery');
    expect(c.isFollowing, isTrue);
    expect(await pending, isTrue);
    expect(c.isFollowing, isFalse);
    expect(c.followError, isNull);
    expect(c.calendars.map((c) => c.name), ['Archery', 'School terms']);
    expect(quark.reloads, 1);
  });

  test('a refused follow keeps the reason and adds nothing', () async {
    final quark = _Quark([school])
      ..refuseFollow = const FollowCalendarRefused(
        400,
        FollowRefusal.homeNetwork,
      );
    final c = quark.controller();
    await c.load();
    expect(await c.follow('http://192.168.1.5/cal', ''), isFalse);
    expect(
      Errors.message(c.followError, 'follow the calendar'),
      Errors.followRefused(FollowRefusal.homeNetwork),
    );
    expect(c.calendars, [school]);
    expect(quark.reloads, 0);
    c.clearFollowError();
    expect(c.followError, isNull);
  });

  test(
    'rename keeps the events; recolor and stop following reload them',
    () async {
      final quark = _Quark([school, swim]);
      final c = quark.controller();
      await c.load();
      await c.rename(3, 'Term dates');
      expect(c.byId(3)?.name, 'Term dates');
      expect(quark.reloads, 0);

      await c.recolor(3, 5);
      expect(c.byId(3)?.colorIndex, 5);
      expect(quark.updates, [(3, 'Term dates', null), (3, null, 5)]);
      expect(quark.reloads, 1);

      await c.unfollow(4);
      expect(quark.removed, [4]);
      expect(c.byId(4), isNull);
      expect(quark.reloads, 2);
    },
  );
}
