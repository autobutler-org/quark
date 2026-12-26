import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/invite_controller.dart';
import 'package:quark/models/user_invitation.dart';
import 'package:quark/pages/invite_page.dart';
import 'package:quark/utils/phone_backup_config.dart';

/// The mobile data question the invitation's photo backup step asks (#5565).
void main() {
  const code = 'abcdefghijklmnopqrstuvwxyz234567';

  for (final (name, expected, act) in [
    (
      'Use mobile data',
      true,
      (WidgetTester tester) => tester.tap(
        find.byKey(const ValueKey('phone_backup_mobile_data_confirm')),
      ),
    ),
    (
      'Wi-Fi only',
      false,
      (WidgetTester tester) => tester.tap(
        find.byKey(const ValueKey('phone_backup_mobile_data_cancel')),
      ),
    ),
    (
      'a dismissal',
      false,
      (WidgetTester tester) => tester.tapAt(const Offset(4, 4)),
    ),
  ]) {
    testWidgets('turning on photo backup asks about mobile data: $name', (
      tester,
    ) async {
      final uri = Uri.parse('/invite?c=$code');
      final answers = <bool?>[];
      final backup = ChangeNotifier();
      final connection = ChangeNotifier();
      final controller = InviteController(
        uri: uri,
        isWeb: true,
        checkInvitation: (_) async => CheckedInvitation(
          username: 'grandma',
          quarkName: 'kitchen',
          expiresAt: DateTime.utc(2027),
        ),
        acceptInvitation:
            ({
              required String code,
              required String username,
              required String password,
            }) async => const AcceptedInvitation(
              sessionToken: 'tok',
              username: 'grandma',
              recoveryPhrase: 'apple banana cedar',
              apps: ['photos'],
              landingApp: 'photos',
            ),
        acceptSession: (_) async {},
        triggerRemoteAccess: () async {},
        supportsPhoneBackup: () => true,
        enablePhoneBackup: ({required pick, required askMobileData}) async =>
            answers.add(await askMobileData()),
        phoneBackupListenable: backup,
        connectionListenable: connection,
        readBackupEnabled: () => answers.isNotEmpty,
        readBackupRunning: () => false,
        readBackupAccessDenied: () => false,
        readBackupStatusText: () => null,
        readRemoteAccessReady: () => false,
      );
      final router = GoRouter(
        initialLocation: '/invite',
        routes: [
          GoRoute(
            path: '/invite',
            builder: (_, _) => InvitePage(uri: uri, controller: controller),
          ),
        ],
      );
      addTearDown(backup.dispose);
      addTearDown(connection.dispose);
      addTearDown(controller.dispose);
      addTearDown(router.dispose);

      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      await tester.pumpAndSettle();
      await controller.submitPassword('sunny morning 2026');
      controller.setPhraseAcknowledged(true);
      await controller.continueFromPhrase();
      await tester.pump(const Duration(seconds: 1));

      final enable = find.byKey(const ValueKey('invite_backup_enable'));
      await tester.ensureVisible(enable);
      await tester.tap(enable);
      await tester.pump(const Duration(seconds: 1));

      expect(find.text(PhoneBackupText.mobileDataTitle), findsOneWidget);
      expect(answers, isEmpty);

      await act(tester);
      await tester.pump(const Duration(seconds: 1));

      expect(answers, [expected]);
      expect(find.text(PhoneBackupText.mobileDataTitle), findsNothing);
    });
  }
}
