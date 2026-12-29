import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _ada = ChatRoomPersonItem(id: 'ada', name: 'Ada Lovelace');
const _sam = ChatRoomPersonItem(id: 'sam', name: 'Sam', isTalking: true);
const _five = [
  _ada,
  ChatRoomPersonItem(id: 'bob', name: 'Bob'),
  ChatRoomPersonItem(id: 'cy', name: 'Cy'),
  ChatRoomPersonItem(id: 'di', name: 'Di'),
  _sam,
];

/// Who is in a voice room, as overlapping pictures (#5938).
void main() {
  Finder key(String value) => find.byKey(ValueKey(value));

  double ringOpacity(WidgetTester tester) =>
      tester.widget<FadeTransition>(key('room_ring_sam')).opacity.value;

  testBothViewports('overlaps the pictures and counts the rest', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const Center(child: QuarkRoomPeople(people: _five)),
      size: size,
    );
    expect(find.text('+2'), findsOneWidget);
    // Sam is last in the room, and shown because he is talking.
    expect(key('room_person_ada'), findsOneWidget);
    expect(key('room_person_bob'), findsOneWidget);
    expect(key('room_person_cy'), findsNothing);
    expect(key('room_person_sam'), findsOneWidget);
    expect(
      tester.getTopLeft(key('avatar_bob')).dx,
      lessThan(tester.getTopLeft(key('avatar_ada')).dx + 28),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('with nobody in the room it takes no space', (tester) async {
    await pumpAt(tester, const Center(child: QuarkRoomPeople(people: [])));
    expect(tester.getSize(find.byType(QuarkRoomPeople)), Size.zero);
  });

  testWidgets('a screen reader hears everyone, and who is talking', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpAt(tester, const Center(child: QuarkRoomPeople(people: _five)));
    expect(
      find.bySemanticsLabel(
        'In voice: Ada Lovelace, Bob, Cy, Di, Sam (talking)',
      ),
      findsOneWidget,
    );
    handle.dispose();
  });

  testWidgets('only someone talking has a ring, and nothing moves for it', (
    tester,
  ) async {
    Future<Offset> pumpSam({required bool isTalking}) async {
      await pumpAt(
        tester,
        Center(
          child: QuarkRoomPeople(
            people: [
              _ada,
              ChatRoomPersonItem(id: 'sam', name: 'Sam', isTalking: isTalking),
            ],
          ),
        ),
      );
      return tester.getTopLeft(key('avatar_sam'));
    }

    final quiet = await pumpSam(isTalking: false);
    expect(key('room_ring_sam'), findsNothing);
    final talking = await pumpSam(isTalking: true);
    expect(key('room_ring_sam'), findsOneWidget);
    expect(key('room_ring_ada'), findsNothing);
    expect(talking, quiet);

    await pumpSam(isTalking: false);
    // Past the app's own theme change, which each pump starts.
    await tester.pump(const Duration(seconds: 1));
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('the ring pulses, and stops when motion is reduced', (
    tester,
  ) async {
    await pumpAt(tester, const Center(child: QuarkRoomPeople(people: [_sam])));
    await tester.pump(const Duration(milliseconds: 350));
    expect(ringOpacity(tester), lessThan(1));

    reduceMotion(tester);
    await tester.pump();
    expect(ringOpacity(tester), 1);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('the platform turning animations off holds the ring still', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const MediaQuery(
        data: MediaQueryData(disableAnimations: true),
        child: Center(child: QuarkRoomPeople(people: [_sam])),
      ),
    );
    expect(ringOpacity(tester), 1);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('builds the pictures the app supplies', (tester) async {
    final asked = <String>[];
    await pumpAt(
      tester,
      Center(
        child: QuarkRoomPeople(
          people: const [_ada],
          avatarBuilder: (context, id, size) {
            asked.add(id);
            return SizedBox.square(dimension: size);
          },
        ),
      ),
    );
    expect(asked, ['ada']);
  });

  testLargeText('holds together', (tester, size) async {
    await pumpAt(
      tester,
      const Center(child: QuarkRoomPeople(people: _five)),
      size: size,
    );
    await expectHoldsTogether(tester, size);
  });
}
