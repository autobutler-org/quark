import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports('renders QR code, instructions, and copy actions', (
    tester,
    size,
  ) async {
    final events = <String>[];

    await pumpAt(
      tester,
      ShareInvitationDialog(
        username: 'grandma',
        qrLink:
            'quark://app/invite?v=1&n=kitchen&h=kitchen.local&c=abcdef2345678901',
        expiresLabel: 'Works once, for 7 days.',
        onCopyLink: () => events.add('copyLink'),
        onCopyCode: () => events.add('copyCode'),
        onDone: () => events.add('done'),
      ),
      size: size,
    );

    expect(find.text('Invite grandma'), findsOneWidget);
    expect(find.byKey(const ValueKey('share_invitation_qr')), findsOneWidget);
    expect(find.text('Works once, for 7 days.'), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('share_invitation_copy_link')),
    );
    await tester.tap(find.byKey(const ValueKey('share_invitation_copy_link')));
    await tester.ensureVisible(
      find.byKey(const ValueKey('share_invitation_copy_code')),
    );
    await tester.tap(find.byKey(const ValueKey('share_invitation_copy_code')));
    await tester.ensureVisible(
      find.byKey(const ValueKey('share_invitation_done')),
    );
    await tester.tap(find.byKey(const ValueKey('share_invitation_done')));
    await tester.pump();

    expect(events, const ['copyLink', 'copyCode', 'done']);
    expect(tester.takeException(), isNull);
  });
}
