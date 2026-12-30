import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// One person's camera in a voice room (#5845).
void main() {
  Finder key(String value) => find.byKey(ValueKey(value));
  Widget picture({
    bool isShowing = true,
    bool isTalking = false,
    VoidCallback? onChooseCamera,
  }) => Center(
    child: SizedBox(
      width: 160,
      height: 90,
      child: QuarkRoomPicture(
        item: ChatRoomPictureItem(
          person: ChatRoomPersonItem(
            id: 'ada',
            name: 'Ada with a very long name',
            isTalking: isTalking,
          ),
          isShowing: isShowing,
        ),
        pictureBuilder: (_, id) => SizedBox.expand(key: ValueKey('video_$id')),
        onChooseCamera: onChooseCamera,
      ),
    ),
  );

  testWidgets('covers a picture that is not showing, and keeps it built', (
    tester,
  ) async {
    await pumpAt(tester, picture(isShowing: false));
    expect(key('video_ada'), findsOneWidget);
    expect(
      tester.getRect(key('room_picture_avatar_ada')),
      tester.getRect(key('video_ada')),
    );
    final element = tester.element(key('video_ada'));

    await pumpAt(tester, picture());
    expect(key('room_picture_avatar_ada'), findsNothing);
    expect(tester.element(key('video_ada')), same(element));
  });

  testWidgets('a screen reader hears whose it is and who is talking', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpAt(tester, picture(isTalking: true));
    expect(
      find.bySemanticsLabel('Ada with a very long name, camera on, talking'),
      findsOneWidget,
    );
    await pumpAt(tester, picture(isShowing: false));
    expect(
      find.bySemanticsLabel(
        'Ada with a very long name, camera on, picture not showing',
      ),
      findsOneWidget,
    );
    handle.dispose();
  });

  testTextScales('holds together with its camera button', (tester, size) async {
    var chosen = 0;
    await pumpAt(tester, picture(onChooseCamera: () => chosen++), size: size);
    await tester.tap(key('room_picture_camera'));
    expect(chosen, 1);
    await expectHoldsTogether(tester, size);
  });
}
