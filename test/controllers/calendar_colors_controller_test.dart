import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/calendar_colors_controller.dart';
import 'package:quark/models/calendar_person.dart';
import 'package:quark/utils/error_text.dart';

/// Settings › Calendar color (#4838): who is listed, and a pick saved, or
/// put back when the save fails.
void main() {
  const household = [
    CalendarPerson(id: 1, username: 'maya', colorIndex: 0),
    CalendarPerson(id: 2, username: 'sam', colorIndex: 1),
    CalendarPerson(id: 3, username: 'robin', colorIndex: 2),
  ];

  CalendarColorsController controller({
    bool admin = false,
    Future<CalendarPerson> Function(String, int)? setColor,
  }) => CalendarColorsController(
    listPeople: () async => household,
    setColor:
        setColor ??
        (name, index) async =>
            household.firstWhere((p) => p.username == name).withColor(index),
    currentUsername: () => 'sam',
    isAdmin: () => admin,
  );

  test('lists the account alone, or everyone for an admin', () async {
    final mine = controller();
    expect(mine.isLoading, isTrue);
    await mine.load();
    expect(mine.isLoading, isFalse);
    expect([for (final p in mine.people) p.username], ['sam']);

    final admin = controller(admin: true);
    await admin.load();
    expect(
      [for (final p in admin.people) p.username],
      ['sam', 'maya', 'robin'],
    );
  });

  test('a pick shows at once and is saved', () async {
    final saved = <(String, int)>[];
    final c = controller(
      admin: true,
      setColor: (name, index) async {
        saved.add((name, index));
        return household.firstWhere((p) => p.username == name).withColor(index);
      },
    );
    await c.load();
    final pending = c.setColor('robin', 5);
    expect(c.people.firstWhere((p) => p.username == 'robin').colorIndex, 5);
    await pending;
    expect(saved, [('robin', 5)]);
    expect(c.error, isNull);
  });

  test('a failed save puts the color back', () async {
    final c = controller(
      setColor: (_, _) async => throw ApiException(500, 'set a color'),
    );
    await c.load();
    await c.setColor('sam', 4);
    expect(c.people.single.colorIndex, 1);
    expect(c.error, isA<ApiException>());
    expect(c.errorAction, 'save the calendar color');
  });
}
