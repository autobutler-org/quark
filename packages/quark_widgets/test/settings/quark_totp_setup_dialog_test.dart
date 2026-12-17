// cspell:ignore JBSW EHPK
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  const sampleSecret = 'JBSWY3DPEHPK3PXP';
  const sampleUri =
      'otpauth://totp/Quark:alice?secret=$sampleSecret&issuer=Quark&algorithm=SHA1&digits=6&period=30';

  testBothViewports(
    'QuarkTotpSetupDialog renders cleanly and meets tap target guidelines',
    (tester, size) async {
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: QuarkTotpSetupDialog(
              otpauthUri: sampleUri,
              secret: sampleSecret,
              onCopySecret: (_) async {},
              onVerify: (_) {},
              onCancel: () {},
            ),
          ),
        ),
        size: size,
      );

      expect(find.byKey(const ValueKey('totp_setup_qr')), findsOneWidget);
      expect(find.text('JBSW Y3DP EHPK 3PXP'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await expectTapTargetGuidelines(tester);
    },
  );

  testWidgets('QuarkTotpSetupDialog filters to 6 digits and fires callbacks', (
    tester,
  ) async {
    String? verified;
    String? copied;
    var canceled = false;

    await pumpAt(
      tester,
      SingleChildScrollView(
        child: QuarkTotpSetupDialog(
          otpauthUri: sampleUri,
          secret: sampleSecret,
          onCopySecret: (value) async => copied = value,
          onVerify: (code) => verified = code,
          onCancel: () => canceled = true,
        ),
      ),
    );

    final verifyButton = find.byKey(const ValueKey('totp_setup_verify'));
    expect(tester.widget<FilledButton>(verifyButton).onPressed, isNull);

    await tester.enterText(
      find.byKey(const ValueKey('totp_setup_code_field')),
      '12a34b5678',
    );
    await tester.pump();
    expect(find.text('123456'), findsOneWidget);
    expect(tester.widget<FilledButton>(verifyButton).onPressed, isNotNull);

    await tester.tap(verifyButton);
    await tester.pump();
    expect(verified, '123456');

    await tester.tap(find.byKey(const ValueKey('copy_button')));
    await tester.pump();
    expect(copied, sampleSecret);

    await tester.tap(find.byKey(const ValueKey('totp_setup_cancel')));
    await tester.pump();
    expect(canceled, isTrue);
  });

  testWidgets('QuarkTotpSetupDialog renders error and working state', (
    tester,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: QuarkTotpSetupDialog(
          otpauthUri: sampleUri,
          secret: sampleSecret,
          isWorking: true,
          error: 'Invalid code.',
          onVerify: (_) {},
          onCancel: () {},
        ),
      ),
    );

    expect(find.byKey(const ValueKey('totp_setup_error')), findsOneWidget);
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(
      tester
          .widget<TextButton>(find.byKey(const ValueKey('totp_setup_cancel')))
          .onPressed,
      isNull,
    );
  });
}
