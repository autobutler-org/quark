import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports('lists pending invitations and fires cancel', (
    tester,
    size,
  ) async {
    final canceled = <int>[];

    await pumpAt(
      tester,
      PendingInvitationList(
        invitations: const [
          PendingInvitationItem(
            id: 10,
            username: 'grandma',
            expiresLabel: 'Expires in 6 days',
          ),
          PendingInvitationItem(
            id: 11,
            username: 'grandpa',
            expiresLabel: 'Expires in 2 days',
          ),
        ],
        busyIds: const {11},
        onCancel: canceled.add,
      ),
      size: size,
    );

    expect(find.text('grandma'), findsOneWidget);
    expect(find.text('Expires in 6 days'), findsOneWidget);
    expect(find.text('grandpa'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('pending_invitation_cancel_11')),
      findsNothing,
    );

    await tester.tap(
      find.byKey(const ValueKey('pending_invitation_cancel_10')),
    );
    await tester.pump();

    expect(canceled, const [10]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('renders empty and error states', (tester) async {
    await pumpAt(
      tester,
      const PendingInvitationList(invitations: []),
      size: narrowViewport,
    );
    expect(find.text('No pending invitations'), findsOneWidget);

    await pumpAt(
      tester,
      const PendingInvitationList(
        invitations: [],
        error: "Couldn't load pending invitations.",
      ),
      size: narrowViewport,
    );
    expect(find.text("Couldn't load pending invitations."), findsOneWidget);
  });
}
