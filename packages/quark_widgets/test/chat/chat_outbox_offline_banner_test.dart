import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports('renders offline message, detail, and Try again button', (
    tester,
    size,
  ) async {
    var retried = 0;
    await pumpAt(
      tester,
      Align(
        alignment: Alignment.topCenter,
        child: ChatOutboxOfflineBanner(
          message:
              "Can't reach your Quark. Messages you send will wait until you reconnect.",
          pendingLabel: '2 waiting to send',
          detail:
              'Messages you send while offline will send when you reconnect, as long as this tab stays open.',
          onTryAgain: () => retried++,
        ),
      ),
      size: size,
    );

    expect(
      find.byKey(const ValueKey('chat_outbox_offline_banner')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('chat_outbox_offline_pending')),
      findsOneWidget,
    );
    expect(find.text('2 waiting to send'), findsOneWidget);
    expect(
      find.text(
        "Can't reach your Quark. Messages you send will wait until you reconnect.",
      ),
      findsOneWidget,
    );
    expect(
      find.text(
        'Messages you send while offline will send when you reconnect, as long as this tab stays open.',
      ),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey('chat_outbox_offline_try_again')),
    );
    expect(retried, 1);
    expect(tester.takeException(), isNull);
    await expectTapTargetGuidelines(tester);
  });

  testWidgets('disables Try again and shows QuarkLoader while busy', (
    tester,
  ) async {
    var retried = 0;
    await pumpAt(
      tester,
      ChatOutboxOfflineBanner(
        message: "Can't reach your Quark.",
        isBusy: true,
        onTryAgain: () => retried++,
      ),
      size: wideViewport,
    );

    expect(find.byType(QuarkLoader), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('chat_outbox_offline_try_again')),
    );
    expect(retried, 0);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
