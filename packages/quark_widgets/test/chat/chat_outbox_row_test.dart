import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports(
    'queued row shows Waiting to send with Copy to draft and Discard',
    (tester, size) async {
      final log = <String>[];
      await pumpAt(
        tester,
        Align(
          alignment: Alignment.bottomCenter,
          child: ChatOutboxRow(
            item: const ChatOutboxItem(
              id: 'q1',
              text: 'Pick up milk on the way home',
              state: ChatOutboxItemState.queued,
              statusLabel: 'Waiting to send',
              writtenLabel: 'Written 2:14 PM',
            ),
            onCopyToDraft: () => log.add('draft'),
            onDiscard: () => log.add('discard'),
          ),
        ),
        size: size,
      );

      expect(find.byKey(const ValueKey('chat_outbox_row_q1')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('chat_outbox_queued_q1')),
        findsOneWidget,
      );
      expect(find.text('Pick up milk on the way home'), findsOneWidget);
      expect(find.text('Waiting to send · Written 2:14 PM'), findsOneWidget);
      expect(find.byKey(const ValueKey('chat_outbox_retry_q1')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('chat_outbox_draft_q1')));
      await tester.tap(find.byKey(const ValueKey('chat_outbox_discard_q1')));
      expect(log, ['draft', 'discard']);
      expect(tester.takeException(), isNull);
      await expectTapTargetGuidelines(tester);
    },
  );

  testBothViewports(
    'failed row shows Retry, Copy to draft, and Discard as 48dp targets',
    (tester, size) async {
      final log = <String>[];
      await pumpAt(
        tester,
        Align(
          alignment: Alignment.bottomCenter,
          child: ChatOutboxRow(
            item: const ChatOutboxItem(
              id: 'f1',
              text: 'Long note that failed',
              state: ChatOutboxItemState.failed,
              error: 'This message waited too long to send.',
            ),
            onRetry: () => log.add('retry'),
            onCopyToDraft: () => log.add('draft'),
            onDiscard: () => log.add('discard'),
          ),
        ),
        size: size,
      );

      expect(
        find.byKey(const ValueKey('chat_outbox_failed_f1')),
        findsOneWidget,
      );
      expect(
        find.text('This message waited too long to send.'),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('chat_outbox_retry_f1')));
      await tester.tap(find.byKey(const ValueKey('chat_outbox_draft_f1')));
      await tester.tap(find.byKey(const ValueKey('chat_outbox_discard_f1')));
      expect(log, ['retry', 'draft', 'discard']);
      expect(tester.takeException(), isNull);
      await expectTapTargetGuidelines(tester);
    },
  );

  testBothViewports('sending row renders QuarkLoader and hides actions', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const Align(
        alignment: Alignment.bottomCenter,
        child: ChatOutboxRow(
          item: ChatOutboxItem(
            id: 's1',
            text: 'Sending now',
            state: ChatOutboxItemState.sending,
            statusLabel: 'Sending…',
          ),
        ),
      ),
      size: size,
    );

    expect(
      find.byKey(const ValueKey('chat_outbox_sending_s1')),
      findsOneWidget,
    );
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.text('Sending…'), findsOneWidget);
    expect(find.byKey(const ValueKey('chat_outbox_retry_s1')), findsNothing);
    expect(find.byKey(const ValueKey('chat_outbox_draft_s1')), findsNothing);
    expect(find.byKey(const ValueKey('chat_outbox_discard_s1')), findsNothing);
    expect(tester.takeException(), isNull);

    // Unmount animating QuarkLoader cleanly.
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'paused row shows warning indicator and hides Copy to draft when disabled',
    (tester) async {
      await pumpAt(
        tester,
        ChatOutboxRow(
          item: const ChatOutboxItem(
            id: 'p1',
            text: 'Sticker: waving cat',
            state: ChatOutboxItemState.paused,
            statusLabel: "Paused until you review Bob's encryption key.",
            canCopyToDraft: false,
          ),
          onCopyToDraft: () {},
          onDiscard: () {},
        ),
        size: narrowViewport,
      );

      expect(
        find.byKey(const ValueKey('chat_outbox_paused_p1')),
        findsOneWidget,
      );
      expect(
        find.text("Paused until you review Bob's encryption key."),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('chat_outbox_draft_p1')), findsNothing);
      expect(
        find.byKey(const ValueKey('chat_outbox_discard_p1')),
        findsOneWidget,
      );
    },
  );
}
