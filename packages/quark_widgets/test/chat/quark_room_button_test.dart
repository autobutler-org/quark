import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The header's button into and out of a voice room (#5938).
void main() {
  const button = ValueKey('room_button');
  const reason = 'Update Quark to use voice.';

  Future<List<String>> pumpButton(
    WidgetTester tester,
    ChatRoomButtonState state, {
    Size size = wideViewport,
  }) async {
    final events = <String>[];
    await pumpAt(
      tester,
      Center(
        child: QuarkRoomButton(
          state: state,
          unavailableReason: reason,
          onJoin: () => events.add('join'),
          onLeave: () => events.add('leave'),
        ),
      ),
      size: size,
    );
    return events;
  }

  Finder tooltip(String message) => find.byWidgetPredicate(
    (widget) => widget is Tooltip && widget.message == message,
  );

  for (final (state, icon, label, message, event) in const [
    (
      ChatRoomButtonState.join,
      QuarkIcons.headphones,
      'Join voice',
      'Join voice',
      'join',
    ),
    (ChatRoomButtonState.joining, null, 'Joining', 'Joining voice', null),
    (
      ChatRoomButtonState.leave,
      QuarkIcons.leave_room,
      'Leave voice',
      'Leave voice',
      'leave',
    ),
    (
      ChatRoomButtonState.full,
      QuarkIcons.group_outlined,
      'Voice is full',
      'Voice is full. You can join when someone leaves.',
      null,
    ),
    (
      ChatRoomButtonState.waitingForKey,
      QuarkIcons.key,
      'Waiting for key',
      'Waiting for the key to this channel',
      null,
    ),
    (
      ChatRoomButtonState.unavailable,
      QuarkIcons.headset_off,
      'Voice unavailable',
      reason,
      null,
    ),
  ]) {
    testBothViewports('${state.name} says what it does', (tester, size) async {
      final events = await pumpButton(tester, state, size: size);
      expect(tooltip(message), findsOneWidget);
      expect(
        find.text(label),
        size == wideViewport ? findsOneWidget : findsNothing,
      );
      if (icon == null) {
        expect(find.byType(QuarkLoader), findsOneWidget);
      } else {
        expect(find.byIcon(icon), findsOneWidget);
      }
      await tester.tap(find.byKey(button));
      expect(events, [?event]);
      expect(tester.takeException(), isNull);
    });

    testLargeText('${state.name} holds together', (tester, size) async {
      await pumpButton(tester, state, size: size);
      await expectHoldsTogether(tester, size);
    });
  }
}
