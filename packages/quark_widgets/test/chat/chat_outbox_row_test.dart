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

  testBothViewports(
    'queued row with attachment shows badge, Edit, and Cancel as 48dp targets',
    (tester, size) async {
      final log = <String>[];
      await pumpAt(
        tester,
        Align(
          alignment: Alignment.bottomCenter,
          child: ChatOutboxRow(
            item: const ChatOutboxItem(
              id: 'att-row',
              text: 'Vacation photo',
              state: ChatOutboxItemState.queued,
              statusLabel: 'Waiting to send',
              canEdit: true,
              canCopyToDraft: false,
              attachments: [
                ChatOutboxAttachmentBadge(
                  id: 'file-1',
                  name: 'sunset.jpg',
                  sizeLabel: '2.4 MB',
                ),
              ],
            ),
            onEdit: () => log.add('edit'),
            onCancel: () => log.add('cancel'),
          ),
        ),
        size: size,
      );

      expect(
        find.byKey(const ValueKey('chat_outbox_attachment_file-1')),
        findsOneWidget,
      );
      expect(find.text('sunset.jpg (2.4 MB)'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('chat_outbox_edit_att-row')));
      await tester.tap(
        find.byKey(const ValueKey('chat_outbox_cancel_att-row')),
      );
      expect(log, ['edit', 'cancel']);
      expect(tester.takeException(), isNull);
      await expectTapTargetGuidelines(tester);
    },
  );

  testBothViewports(
    'failed row supports Tap to try again and hides retry when attachment is missing',
    (tester, size) async {
      var retried = 0;
      await pumpAt(
        tester,
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ChatOutboxRow(
              item: const ChatOutboxItem(
                id: 'tap-retry',
                text: 'Retryable send',
                state: ChatOutboxItemState.failed,
                error: "Couldn't send. Tap to try again",
              ),
              onRetry: () => retried++,
              onCancel: () {},
            ),
            ChatOutboxRow(
              item: const ChatOutboxItem(
                id: 'no-retry',
                text: 'Missing file send',
                state: ChatOutboxItemState.failed,
                error: 'The attached file is no longer on this device.',
                canRetry: false,
              ),
              onRetry: () => retried++,
              onCancel: () {},
            ),
          ],
        ),
        size: size,
      );

      expect(find.text("Couldn't send. Tap to try again"), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('chat_outbox_tap_retry_tap-retry')),
      );
      expect(retried, 1);

      expect(
        find.byKey(const ValueKey('chat_outbox_tap_retry_no-retry')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('chat_outbox_retry_no-retry')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await expectTapTargetGuidelines(tester);
    },
  );

  testBothViewports(
    'uploading row shows determinate progress bar and Cancel button; sent row shows Sent',
    (tester, size) async {
      var canceled = 0;
      await pumpAt(
        tester,
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ChatOutboxRow(
              item: const ChatOutboxItem(
                id: 'up-1',
                text: 'Uploading clip',
                state: ChatOutboxItemState.sending,
                statusLabel: 'Uploading attachment (50%)…',
                uploadProgress: 0.5,
                attachments: [
                  ChatOutboxAttachmentBadge(
                    id: 'clip-1',
                    name: 'clip.mp4',
                    sizeLabel: '12.0 MB',
                    progress: 0.5,
                  ),
                ],
              ),
              onCancel: () => canceled++,
            ),
            const ChatOutboxRow(
              item: ChatOutboxItem(
                id: 'sent-1',
                text: 'Delivered message',
                state: ChatOutboxItemState.sent,
                statusLabel: 'Sent',
              ),
            ),
          ],
        ),
        size: size,
      );

      expect(
        find.byKey(const ValueKey('chat_outbox_progress_up-1')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('chat_outbox_cancel_up-1')));
      expect(canceled, 1);

      expect(
        find.byKey(const ValueKey('chat_outbox_sent_sent-1')),
        findsOneWidget,
      );
      expect(find.text('Sent'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testBothViewports(
    'scheduled row shows Scheduled for <time> with Send now, Edit, and Cancel (#5499)',
    (tester, size) async {
      final log = <String>[];
      await pumpAt(
        tester,
        Align(
          alignment: Alignment.bottomCenter,
          child: ChatOutboxRow(
            item: const ChatOutboxItem(
              id: 'scheduled-1',
              text: 'Morning coffee is ready',
              state: ChatOutboxItemState.scheduled,
              statusLabel: 'Scheduled for tomorrow, 08:00',
              canSendNow: true,
              canEdit: true,
              canCopyToDraft: true,
            ),
            onSendNow: () => log.add('send_now'),
            onEdit: () => log.add('edit'),
            onCopyToDraft: () => log.add('draft'),
            onCancel: () => log.add('cancel'),
          ),
        ),
        size: size,
      );

      expect(
        find.byKey(const ValueKey('chat_outbox_scheduled_scheduled-1')),
        findsOneWidget,
      );
      expect(find.text('Morning coffee is ready'), findsOneWidget);
      expect(find.text('Scheduled for tomorrow, 08:00'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('chat_outbox_send_now_scheduled-1')),
      );
      await tester.tap(
        find.byKey(const ValueKey('chat_outbox_edit_scheduled-1')),
      );
      await tester.tap(
        find.byKey(const ValueKey('chat_outbox_draft_scheduled-1')),
      );
      await tester.tap(
        find.byKey(const ValueKey('chat_outbox_cancel_scheduled-1')),
      );
      expect(log, ['send_now', 'edit', 'draft', 'cancel']);
      expect(tester.takeException(), isNull);
      await expectTapTargetGuidelines(tester);
    },
  );
}
