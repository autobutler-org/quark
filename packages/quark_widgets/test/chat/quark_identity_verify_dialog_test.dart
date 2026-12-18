import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _sampleSafetyNumber =
    '01234 56789 01234 56789 01234 56789 '
    '01234 56789 01234 56789 01234 56789';

void main() {
  const confirmKey = ValueKey('identity_verify_confirm');
  const clearKey = ValueKey('identity_verify_clear');
  const cancelKey = ValueKey('identity_verify_cancel');
  const numberKey = ValueKey('identity_verify_safety_number');
  const errorKey = ValueKey('identity_verify_error');

  for (final status in ChatMemberTrustStatus.values) {
    testBothViewports('${status.name} renders cleanly and meets tap targets', (
      tester,
      size,
    ) async {
      final events = <String>[];
      await pumpAt(
        tester,
        QuarkIdentityVerifyDialog(
          memberName: 'Bob',
          status: status,
          safetyNumber: _sampleSafetyNumber,
          onCopy: (text) async => events.add('copy:$text'),
          onMarkVerified: () => events.add('verify'),
          onClearVerification: () => events.add('clear'),
          onCancel: () => events.add('cancel'),
        ),
        size: size,
      );

      expect(find.text('Verify Bob'), findsOneWidget);
      expect(
        find.text(QuarkIdentityVerifyDialog.statusLabelOf(status)),
        findsOneWidget,
      );
      expect(find.byKey(numberKey), findsOneWidget);
      expect(find.text(_sampleSafetyNumber), findsOneWidget);

      if (status == ChatMemberTrustStatus.changed) {
        expect(find.textContaining('identity key changed'), findsOneWidget);
        expect(find.text('Re-verify identity'), findsOneWidget);
        expect(find.byKey(clearKey), findsNothing);
      } else if (status == ChatMemberTrustStatus.unverified) {
        expect(find.text('Mark verified'), findsOneWidget);
        expect(find.byKey(clearKey), findsNothing);
      } else {
        expect(find.text('Remove verification'), findsOneWidget);
        expect(find.byKey(confirmKey), findsNothing);
      }

      expect(tester.takeException(), isNull);
      await expectTapTargetGuidelines(tester);
    });
  }

  testWidgets('fires verify, copy, clear, and cancel callbacks', (
    tester,
  ) async {
    final events = <String>[];
    await pumpAt(
      tester,
      QuarkIdentityVerifyDialog(
        memberName: 'Bob',
        status: ChatMemberTrustStatus.unverified,
        safetyNumber: _sampleSafetyNumber,
        onCopy: (text) async => events.add('copy'),
        onMarkVerified: () => events.add('verify'),
        onCancel: () => events.add('cancel'),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('copy_button')));
    await tester.tap(find.byKey(confirmKey));
    await tester.tap(find.byKey(cancelKey));
    expect(events, ['copy', 'verify', 'cancel']);

    events.clear();
    await pumpAt(
      tester,
      QuarkIdentityVerifyDialog(
        memberName: 'Bob',
        status: ChatMemberTrustStatus.verified,
        safetyNumber: _sampleSafetyNumber,
        onClearVerification: () => events.add('clear'),
        onCancel: () => events.add('cancel'),
      ),
    );

    await tester.tap(find.byKey(clearKey));
    expect(events, ['clear']);
  });

  testBothViewports('shows loader while loading and disables confirm', (
    tester,
    size,
  ) async {
    var verified = false;
    await pumpAt(
      tester,
      QuarkIdentityVerifyDialog(
        memberName: 'Bob',
        status: ChatMemberTrustStatus.unverified,
        isLoading: true,
        onMarkVerified: () => verified = true,
        onCancel: () {},
      ),
      size: size,
    );

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.byKey(numberKey), findsNothing);
    await tester.tap(find.byKey(confirmKey), warnIfMissed: false);
    expect(verified, isFalse);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('renders error or no-keys state cleanly', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      QuarkIdentityVerifyDialog(
        memberName: 'Bob',
        status: ChatMemberTrustStatus.unverified,
        error: "Couldn't load the safety number.",
        onMarkVerified: () {},
        onCancel: () {},
      ),
      size: size,
    );
    expect(find.byKey(errorKey), findsOneWidget);
    expect(find.text("Couldn't load the safety number."), findsOneWidget);
    expect(tester.takeException(), isNull);

    await pumpAt(
      tester,
      QuarkIdentityVerifyDialog(
        memberName: 'Bob',
        status: ChatMemberTrustStatus.unverified,
        onMarkVerified: () {},
        onCancel: () {},
      ),
      size: size,
    );
    expect(find.text("Bob hasn't set up chat encryption yet."), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('disables actions while submitting', (tester) async {
    final events = <String>[];
    await pumpAt(
      tester,
      QuarkIdentityVerifyDialog(
        memberName: 'Bob',
        status: ChatMemberTrustStatus.changed,
        safetyNumber: _sampleSafetyNumber,
        isSubmitting: true,
        onMarkVerified: () => events.add('verify'),
        onCancel: () => events.add('cancel'),
      ),
    );

    expect(find.byType(QuarkLoader), findsOneWidget);
    await tester.tap(find.byKey(confirmKey), warnIfMissed: false);
    await tester.tap(find.byKey(cancelKey), warnIfMissed: false);
    expect(events, isEmpty);
  });
}
