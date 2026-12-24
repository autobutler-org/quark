import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports(
    'renders Waiting to send, Sent, and Couldn\'t send. Tap to try again',
    (tester, size) async {
      var retried = 0;
      await pumpAt(
        tester,
        Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const ChatOutboxDeliveryMark(
                id: 'w1',
                state: ChatOutboxDeliveryState.waiting,
              ),
              const ChatOutboxDeliveryMark(
                id: 's1',
                state: ChatOutboxDeliveryState.sent,
              ),
              ChatOutboxDeliveryMark(
                id: 'f1',
                state: ChatOutboxDeliveryState.failed,
                onTap: () => retried++,
              ),
            ],
          ),
        ),
        size: size,
      );

      expect(
        find.byKey(const ValueKey('chat_outbox_delivery_mark_w1')),
        findsOneWidget,
      );
      expect(find.text('Waiting to send'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('chat_outbox_delivery_mark_s1')),
        findsOneWidget,
      );
      expect(find.text('Sent'), findsOneWidget);
      expect(find.text("Couldn't send. Tap to try again"), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('chat_outbox_delivery_tap_f1')),
      );
      expect(retried, 1);
      expect(tester.takeException(), isNull);
      await expectTapTargetGuidelines(tester);
    },
  );

  testWidgets('renders QuarkLoader when sending and custom paused copy', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          ChatOutboxDeliveryMark(
            id: 'send1',
            state: ChatOutboxDeliveryState.sending,
          ),
          ChatOutboxDeliveryMark(
            id: 'pause1',
            state: ChatOutboxDeliveryState.paused,
            label: 'Waiting for the channel key before sending.',
          ),
        ],
      ),
      size: narrowViewport,
    );

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.text('Sending…'), findsOneWidget);
    expect(
      find.text('Waiting for the channel key before sending.'),
      findsOneWidget,
    );

    // Unmount animating QuarkLoader cleanly.
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
