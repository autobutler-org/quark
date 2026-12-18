import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/totp_controller.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/settings/totp/totp_disable_dialog.dart';
import 'package:quark/widgets/settings/totp/totp_password_prompt_dialog.dart';
import 'package:quark/widgets/settings/totp/totp_section.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  test(
    'TotpController runs status -> setup -> verify -> disable lifecycle',
    () async {
      var enabled = false;
      final controller = TotpController(
        getStatusRequest: () async => TotpStatus(enabled: enabled),
        setupRequest: ({required password}) async {
          if (password != 'secret-pw') {
            throw const MessageException(Errors.wrongCurrentPassword);
          }
          return const TotpSetupData(
            secret: 'JBSWY3DPEHPK3PXP',
            otpauthUri:
                'otpauth://totp/Quark:alice?secret=JBSWY3DPEHPK3PXP&issuer=Quark&algorithm=SHA1&digits=6&period=30',
            issuer: 'Quark',
            accountName: 'alice',
          );
        },
        verifyRequest: ({required code}) async {
          if (code != '123456') {
            throw const MessageException(Errors.invalidTotpCode);
          }
          enabled = true;
          return TotpStatus(
            enabled: true,
            enabledAt: DateTime.utc(2026, 12, 17),
          );
        },
        disableRequest: ({required password, required code}) async {
          enabled = false;
          return const TotpStatus(enabled: false);
        },
      );

      await controller.loadStatus();
      expect(controller.enabled, isFalse);

      expect(await controller.startSetup(password: 'wrong'), isFalse);
      expect(controller.dialogError, Errors.wrongCurrentPassword);
      expect(controller.setupData, isNull);

      expect(await controller.startSetup(password: 'secret-pw'), isTrue);
      expect(controller.setupData?.secret, 'JBSWY3DPEHPK3PXP');

      expect(await controller.verifySetup(code: '000000'), isFalse);
      expect(controller.dialogError, Errors.invalidTotpCode);
      expect(controller.enabled, isFalse);

      expect(await controller.verifySetup(code: '123456'), isTrue);
      expect(controller.enabled, isTrue);
      expect(controller.setupData, isNull);

      expect(
        await controller.disable(password: 'secret-pw', code: '654321'),
        isTrue,
      );
      expect(controller.enabled, isFalse);
      controller.dispose();
    },
  );

  testWidgets('TotpSection switches between Set up and Disable actions', (
    tester,
  ) async {
    var setupTapped = false;
    var disableTapped = false;

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
        home: Scaffold(
          body: TotpSection(
            enabled: false,
            isLoading: false,
            onSetup: () => setupTapped = true,
            onDisable: () => disableTapped = true,
          ),
        ),
      ),
    );

    expect(find.text('Off'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('settings_account_totp_setup')));
    expect(setupTapped, isTrue);

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
        home: Scaffold(
          body: TotpSection(
            enabled: true,
            isLoading: false,
            onSetup: () => setupTapped = true,
            onDisable: () => disableTapped = true,
          ),
        ),
      ),
    );

    expect(find.text('Enabled'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('settings_account_totp_disable')),
    );
    expect(disableTapped, isTrue);
  });

  testWidgets('TotpPasswordPromptDialog and TotpDisableDialog submit inputs', (
    tester,
  ) async {
    String? promptPassword;
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
        home: Scaffold(
          body: TotpPasswordPromptDialog(
            onSubmit: (pw) => promptPassword = pw,
            onCancel: () {},
          ),
        ),
      ),
    );
    await tester.enterText(
      find.byKey(const ValueKey('totp_setup_password_field')),
      'my-password',
    );
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey('totp_setup_password_continue')),
    );
    expect(promptPassword, 'my-password');

    String? disablePassword;
    String? disableCode;
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
        home: Scaffold(
          body: TotpDisableDialog(
            onSubmit: (pw, code) {
              disablePassword = pw;
              disableCode = code;
            },
            onCancel: () {},
          ),
        ),
      ),
    );
    await tester.enterText(
      find.byKey(const ValueKey('totp_disable_password_field')),
      'my-password',
    );
    await tester.enterText(
      find.byKey(const ValueKey('totp_disable_code_field')),
      '123456',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('totp_disable_submit')));
    expect(disablePassword, 'my-password');
    expect(disableCode, '123456');
  });
}
