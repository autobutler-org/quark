import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/invite_controller.dart';
import 'package:quark/models/invite_link.dart';
import 'package:quark/models/user_invitation.dart';
import 'package:quark/router.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  const sampleCode = 'abcdefghijklmnopqrstuvwxyz234567';
  const samplePhrase =
      'apple banana cedar delta ember forest garden harbor island jasmine '
      'kettle lemon meadow nectar olive pebble';

  final deepLinkUri = Uri.parse(
    'quark://app/invite?v=1&n=kitchen&h=kitchen.local&h=192.168.1.20&c=$sampleCode',
  );

  Future<UploadTarget?> unusedPicker(
    List<UploadTarget> targets,
    UploadTarget initial,
    String? notice,
  ) async => initial;

  Future<bool?> unusedAsker() async => false;

  group('InviteController', () {
    test(
      'walks end-to-end from invitation link to signed-in phone with photo backup on and lands in Photos',
      () async {
        final backupNotifier = ChangeNotifier();
        final connectionNotifier = ChangeNotifier();
        addTearDown(backupNotifier.dispose);
        addTearDown(connectionNotifier.dispose);

        String? savedAddress;
        LoginResult? acceptedSession;
        var remoteAccessTriggered = false;
        var remoteAccessReady = false;
        var backupEnabled = false;
        var backupRunning = false;
        String? backupStatusText;

        final controller = InviteController(
          uri: deepLinkUri,
          isWeb: false,
          isReachable: (address) async => address == 'https://192.168.1.20',
          useQuark: (InviteLink link, String address) async {
            savedAddress = address;
          },
          checkInvitation: (code) async {
            expect(code, sampleCode);
            return CheckedInvitation(
              username: 'grandma',
              quarkName: 'kitchen',
              expiresAt: DateTime.utc(2026, 7, 1),
            );
          },
          acceptInvitation:
              ({
                required String code,
                required String username,
                required String password,
              }) async {
                expect(code, sampleCode);
                expect(username, 'grandma');
                expect(password, 'sunny morning 2026');
                return const AcceptedInvitation(
                  sessionToken: 'tok-123',
                  username: 'grandma',
                  recoveryPhrase: samplePhrase,
                  apps: ['files', 'photos', 'chat'],
                  landingApp: 'photos',
                );
              },
          acceptSession: (result) async {
            acceptedSession = result;
          },
          triggerRemoteAccess: () async {
            remoteAccessTriggered = true;
            remoteAccessReady = true;
            connectionNotifier.notifyListeners();
          },
          supportsPhoneBackup: () => true,
          enablePhoneBackup: ({required pick, required askMobileData}) async {
            backupEnabled = true;
            backupRunning = true;
            backupStatusText = 'Backing up 12 of 480';
            backupNotifier.notifyListeners();
          },
          phoneBackupListenable: backupNotifier,
          readBackupEnabled: () => backupEnabled,
          readBackupRunning: () => backupRunning,
          readBackupAccessDenied: () => false,
          readBackupStatusText: () => backupStatusText,
          connectionListenable: connectionNotifier,
          readRemoteAccessReady: () => remoteAccessReady,
        );
        addTearDown(controller.dispose);

        // Step 0: connect to first reachable host, pin, and check invitation.
        await controller.start();
        expect(savedAddress, 'https://192.168.1.20');
        expect(controller.step, InvitationOnboardingStep.password);
        expect(controller.username, 'grandma');
        expect(controller.quarkName, 'kitchen');

        // Step 1: choose password -> recovery phrase shown, not signed in yet.
        await controller.submitPassword('sunny morning 2026');
        expect(controller.step, InvitationOnboardingStep.recoveryPhrase);
        expect(controller.recoveryPhrase, samplePhrase);
        expect(acceptedSession, isNull);

        // Cannot continue until acknowledged.
        await controller.continueFromPhrase();
        expect(controller.step, InvitationOnboardingStep.recoveryPhrase);
        expect(acceptedSession, isNull);

        // Step 2: acknowledge recovery phrase -> session saved, remote access triggered, move to photo backup.
        controller.setPhraseAcknowledged(true);
        await controller.continueFromPhrase();
        expect(acceptedSession?.sessionToken, 'tok-123');
        expect(acceptedSession?.username, 'grandma');
        expect(remoteAccessTriggered, isTrue);
        expect(controller.remoteAccessReady, isTrue);
        expect(controller.step, InvitationOnboardingStep.photoBackup);
        expect(controller.finished, isFalse);

        // Step 3: one-tap photo backup -> enabled with plain progress message.
        await controller.enablePhotoBackup(
          pick: unusedPicker,
          askMobileData: unusedAsker,
        );
        expect(controller.backupEnabled, isTrue);
        expect(controller.isBackupRunning, isTrue);
        expect(controller.backupStatusText, 'Backing up 12 of 480');
        expect(controller.backupError, isNull);

        // Finish -> lands in Photos.
        controller.openPhotos();
        expect(controller.finished, isTrue);
        expect(controller.landingRoute, AppRoutes.photos);
      },
    );

    test(
      'on web/desktop skips photo backup step and lands in Photos',
      () async {
        final controller = InviteController(
          uri: Uri.parse('/invite?c=$sampleCode'),
          isWeb: true,
          checkInvitation: (_) async => CheckedInvitation(
            username: 'grandpa',
            quarkName: 'kitchen',
            expiresAt: DateTime.utc(2026, 7, 1),
          ),
          acceptInvitation:
              ({
                required String code,
                required String username,
                required String password,
              }) async => const AcceptedInvitation(
                sessionToken: 'tok-456',
                username: 'grandpa',
                recoveryPhrase: samplePhrase,
                apps: ['files', 'photos'],
                landingApp: 'photos',
              ),
          acceptSession: (_) async {},
          triggerRemoteAccess: () async {},
          supportsPhoneBackup: () => false,
          phoneBackupListenable: ChangeNotifier(),
          connectionListenable: ChangeNotifier(),
          readBackupEnabled: () => false,
          readBackupRunning: () => false,
          readBackupAccessDenied: () => false,
          readBackupStatusText: () => null,
          readRemoteAccessReady: () => false,
        );
        addTearDown(controller.dispose);

        await controller.start();
        expect(controller.step, InvitationOnboardingStep.password);
        await controller.submitPassword('good password');
        controller.setPhraseAcknowledged(true);
        await controller.continueFromPhrase();

        expect(controller.finished, isTrue);
        expect(controller.landingRoute, AppRoutes.photos);
      },
    );

    test(
      'expired or already-used invitation lands on failed with Errors copy',
      () async {
        final controller = InviteController(
          uri: deepLinkUri,
          isWeb: false,
          isReachable: (_) async => true,
          useQuark: (_, _) async {},
          checkInvitation: (_) async =>
              throw const MessageException(Errors.invitationExpired),
          phoneBackupListenable: ChangeNotifier(),
          connectionListenable: ChangeNotifier(),
          readBackupEnabled: () => false,
          readBackupRunning: () => false,
          readBackupAccessDenied: () => false,
          readBackupStatusText: () => null,
          readRemoteAccessReady: () => false,
        );
        addTearDown(controller.dispose);

        await controller.start();
        expect(controller.step, InvitationOnboardingStep.failed);
        expect(
          Errors.message(controller.error, 'open your invitation'),
          Errors.invitationExpired,
        );
      },
    );

    test('an unreachable Quark fails and says whether it is too old', () async {
      addTearDown(() => hostAgeProbe = AuthService.isTooOld);
      for (final tooOld in [false, true]) {
        hostAgeProbe = (_) async => tooOld;
        final controller = InviteController(
          uri: deepLinkUri,
          isWeb: false,
          isReachable: (_) async => false,
          useQuark: (_, _) async {},
          phoneBackupListenable: ChangeNotifier(),
          connectionListenable: ChangeNotifier(),
          readBackupEnabled: () => false,
          readBackupRunning: () => false,
          readBackupAccessDenied: () => false,
          readBackupStatusText: () => null,
          readRemoteAccessReady: () => false,
        );
        addTearDown(controller.dispose);

        await controller.start();
        expect(controller.step, InvitationOnboardingStep.failed);
        expect(
          Errors.message(controller.error, 'open your invitation'),
          tooOld ? Errors.quarkTooOldForApp : Errors.invitationUnreachable,
        );
      }
    });

    test(
      'manual code entry validates empty and invalid text then checks valid code',
      () async {
        final controller = InviteController(
          uri: Uri.parse('/invite'),
          isWeb: false,
          hasActiveHost: () => true,
          checkInvitation: (code) async => CheckedInvitation(
            username: 'aunt',
            quarkName: 'home',
            expiresAt: DateTime.utc(2026, 7, 1),
          ),
          phoneBackupListenable: ChangeNotifier(),
          connectionListenable: ChangeNotifier(),
          readBackupEnabled: () => false,
          readBackupRunning: () => false,
          readBackupAccessDenied: () => false,
          readBackupStatusText: () => null,
          readRemoteAccessReady: () => false,
        );
        addTearDown(controller.dispose);

        await controller.start();
        expect(controller.step, InvitationOnboardingStep.enterCode);

        await controller.submitCodeInput('   ');
        expect(
          Errors.message(controller.error, 'open your invitation'),
          Errors.invitationCodeRequired,
        );

        await controller.submitCodeInput('not a link');
        expect(
          Errors.message(controller.error, 'open your invitation'),
          Errors.invitationLinkInvalid,
        );

        await controller.submitCodeInput(sampleCode);
        expect(controller.step, InvitationOnboardingStep.password);
        expect(controller.username, 'aunt');
      },
    );

    test(
      'denied photo access surfaces PhoneBackupText.noAccess without crashing',
      () async {
        final controller = InviteController(
          uri: Uri.parse('/invite?c=$sampleCode'),
          isWeb: false,
          hasActiveHost: () => true,
          checkInvitation: (_) async => CheckedInvitation(
            username: 'grandma',
            quarkName: 'kitchen',
            expiresAt: DateTime.utc(2026, 7, 1),
          ),
          acceptInvitation:
              ({
                required String code,
                required String username,
                required String password,
              }) async => const AcceptedInvitation(
                sessionToken: 'tok',
                username: 'grandma',
                recoveryPhrase: samplePhrase,
                apps: ['photos'],
                landingApp: 'photos',
              ),
          acceptSession: (_) async {},
          triggerRemoteAccess: () async {},
          supportsPhoneBackup: () => true,
          enablePhoneBackup: ({required pick, required askMobileData}) async {},
          phoneBackupListenable: ChangeNotifier(),
          connectionListenable: ChangeNotifier(),
          readBackupEnabled: () => false,
          readBackupRunning: () => false,
          readBackupAccessDenied: () => true,
          readBackupStatusText: () => null,
          readRemoteAccessReady: () => false,
        );
        addTearDown(controller.dispose);

        await controller.start();
        await controller.submitPassword('sunny morning 2026');
        controller.setPhraseAcknowledged(true);
        await controller.continueFromPhrase();
        await controller.enablePhotoBackup(
          pick: unusedPicker,
          askMobileData: unusedAsker,
        );

        expect(controller.backupEnabled, isFalse);
        expect(
          Errors.message(controller.backupError, 'turn on photo backup'),
          PhoneBackupText.noAccess,
        );

        controller.skipPhotoBackup();
        expect(controller.finished, isTrue);
      },
    );
  });
}
