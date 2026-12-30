import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Everyone's camera in a voice room, above the messages (#5845).
void main() {
  Finder key(String value) => find.byKey(ValueKey(value));
  Widget pictures(int count, {VoidCallback? onChooseCamera}) =>
      QuarkRoomPictures(
        pictures: [
          for (var i = 0; i < count; i++)
            ChatRoomPictureItem(
              person: ChatRoomPersonItem(id: '$i', name: 'Person $i'),
              isShowing: i.isEven,
              isOwn: i == 0,
            ),
        ],
        pictureBuilder: (_, _) => const SizedBox.expand(),
        onChooseCamera: onChooseCamera,
        child: const SizedBox.expand(key: ValueKey('messages')),
      );

  for (final count in [1, 2, 4, 8]) {
    testBothViewports('$count fit above the messages', (tester, size) async {
      var chosen = 0;
      await pumpAt(
        tester,
        pictures(count, onChooseCamera: () => chosen++),
        size: size,
      );
      final messages = tester.getRect(key('messages'));
      expect(messages.height, greaterThanOrEqualTo(size.height / 2));
      final tiles = [
        for (var i = 0; i < count; i++) tester.getRect(key('room_picture_$i')),
      ];
      for (final (i, tile) in tiles.indexed) {
        expect(tile.width / tile.height, closeTo(16 / 9, 0.01));
        expect(tile.width, greaterThanOrEqualTo(100));
        expect(tile.left, greaterThanOrEqualTo(0));
        expect(tile.right, lessThanOrEqualTo(size.width));
        expect(tile.bottom, lessThanOrEqualTo(messages.top));
        for (final other in tiles.skip(i + 1)) {
          expect(tile.overlaps(other), isFalse);
        }
      }
      // Only on the person's own.
      await tester.tap(key('room_picture_camera'));
      expect(chosen, 1);
      await expectHoldsTogether(tester, size);
    });
  }

  testWidgets('the messages stay as pictures come and go', (tester) async {
    await pumpAt(tester, pictures(0));
    expect(key('room_pictures'), findsNothing);
    expect(tester.getSize(key('messages')), wideViewport);
    final element = tester.element(key('messages'));
    await pumpAt(tester, pictures(2));
    expect(key('room_pictures'), findsOneWidget);
    expect(tester.element(key('messages')), same(element));
  });
}
