import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  Widget buildView({
    required InvitationOnboardingStep step,
    String username = 'grandma',
    String? quarkName = 'kitchen',
    String recoveryPhrase =
        'apple banana cedar delta ember forest garden harbor island jasmine '
        'kettle lemon meadow nectar olive pebble',
    bool phraseAcknowledged = false,
    bool showPhotoBackupStep = true,
    bool isSubmitting = false,
    String? error,
    bool backupEnabled = false,
    bool isBackupRunning = false,
    String? backupStatusText,
    String? backupError,
    bool remoteAccessReady = false,
    ValueChanged<String>? onSubmitCode,
    ValueChanged<String>? onSubmitPassword,
    ValueChanged<bool>? onAcknowledgedChanged,
    VoidCallback? onContinueFromPhrase,
    VoidCallback? onCopyPhrase,
    VoidCallback? onSavePhrase,
    bool isSavingPhrase = false,
    String? savePhraseMessage,
    String? savePhraseError,
    VoidCallback? onEnableBackup,
    VoidCallback? onSkipBackup,
    VoidCallback? onOpenPhotos,
    VoidCallback? onSignIn,
    VoidCallback? onRetry,
  }) => InvitationOnboardingView(
    step: step,
    username: username,
    quarkName: quarkName,
    recoveryPhrase: recoveryPhrase,
    phraseAcknowledged: phraseAcknowledged,
    showPhotoBackupStep: showPhotoBackupStep,
    isSubmitting: isSubmitting,
    error: error,
    backupEnabled: backupEnabled,
    isBackupRunning: isBackupRunning,
    backupStatusText: backupStatusText,
    backupError: backupError,
    remoteAccessReady: remoteAccessReady,
    onSubmitCode: onSubmitCode ?? (_) {},
    onSubmitPassword: onSubmitPassword ?? (_) {},
    onAcknowledgedChanged: onAcknowledgedChanged ?? (_) {},
    onContinueFromPhrase: onContinueFromPhrase ?? () {},
    onCopyPhrase: onCopyPhrase,
    onSavePhrase: onSavePhrase,
    isSavingPhrase: isSavingPhrase,
    savePhraseMessage: savePhraseMessage,
    savePhraseError: savePhraseError,
    onEnableBackup: onEnableBackup ?? () {},
    onSkipBackup: onSkipBackup ?? () {},
    onOpenPhotos: onOpenPhotos ?? () {},
    onSignIn: onSignIn ?? () {},
    onRetry: onRetry,
  );

  testBothViewports('enterCode step submits pasted link or code', (
    tester,
    size,
  ) async {
    final codes = <String>[];
    await pumpAt(
      tester,
      buildView(
        step: InvitationOnboardingStep.enterCode,
        onSubmitCode: codes.add,
      ),
      size: size,
    );

    await tester.enterText(
      find.byKey(const ValueKey('invite_code_input')),
      'abcdef2345678901',
    );
    await tester.tap(find.byKey(const ValueKey('invite_code_submit')));
    await tester.pump();

    expect(codes, const ['abcdef2345678901']);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('connecting step renders Quark name and loader', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      buildView(step: InvitationOnboardingStep.connecting),
      size: size,
    );

    expect(find.text('Connecting to kitchen'), findsOneWidget);
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('password step greets user and validates matching fields', (
    tester,
    size,
  ) async {
    final passwords = <String>[];
    await pumpAt(
      tester,
      buildView(
        step: InvitationOnboardingStep.password,
        onSubmitPassword: passwords.add,
      ),
      size: size,
    );

    expect(find.text('Welcome, grandma'), findsOneWidget);
    expect(find.textContaining('kitchen'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('invite_password_field')),
      'sunny morning 2026',
    );
    await tester.enterText(
      find.byKey(const ValueKey('invite_confirm_password_field')),
      'sunny morning 2026',
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('invite_password_submit')),
    );
    await tester.tap(find.byKey(const ValueKey('invite_password_submit')));
    await tester.pump();

    expect(passwords, const ['sunny morning 2026']);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('recoveryPhrase step requires acknowledgement', (
    tester,
    size,
  ) async {
    var acknowledged = false;
    var continued = false;
    await pumpAt(
      tester,
      buildView(
        step: InvitationOnboardingStep.recoveryPhrase,
        phraseAcknowledged: false,
        onAcknowledgedChanged: (v) => acknowledged = v,
        onContinueFromPhrase: () => continued = true,
      ),
      size: size,
    );

    await tester.ensureVisible(
      find.byKey(const ValueKey('invite_phrase_continue')),
    );
    await tester.tap(find.byKey(const ValueKey('invite_phrase_continue')));
    await tester.pump();
    expect(continued, isFalse);

    await tester.ensureVisible(find.byKey(const ValueKey('invite_phrase_ack')));
    await tester.tap(find.byKey(const ValueKey('invite_phrase_ack')));
    await tester.pump();
    expect(acknowledged, isTrue);
    expect(tester.takeException(), isNull);
  });

  testBothViewports(
    'recoveryPhrase step offers copy and save to file with unprotected-file notice and feedback',
    (tester, size) async {
      var copied = false;
      var saved = false;
      await pumpAt(
        tester,
        buildView(
          step: InvitationOnboardingStep.recoveryPhrase,
          onCopyPhrase: () => copied = true,
          onSavePhrase: () => saved = true,
          savePhraseMessage: 'Recovery phrase saved.',
        ),
        size: size,
      );

      expect(find.textContaining('plain, unprotected text'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('invite_phrase_save_status')),
        findsOneWidget,
      );
      expect(find.text('Recovery phrase saved.'), findsOneWidget);

      final copy = find.byKey(const ValueKey('invite_phrase_copy'));
      await tester.ensureVisible(copy);
      await tester.tap(copy);
      await tester.pump();
      expect(copied, isTrue);

      final save = find.byKey(const ValueKey('invite_phrase_save'));
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pump();
      expect(saved, isTrue);
      expect(tester.takeException(), isNull);

      await pumpAt(
        tester,
        buildView(
          step: InvitationOnboardingStep.recoveryPhrase,
          onCopyPhrase: () {},
          onSavePhrase: () {},
          savePhraseError: "Couldn't save the recovery phrase.",
        ),
        size: size,
      );
      expect(
        find.byKey(const ValueKey('invite_phrase_save_error')),
        findsOneWidget,
      );
      expect(find.text("Couldn't save the recovery phrase."), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports(
    'photoBackup step offers one-tap backup and plain progress message',
    (tester, size) async {
      var enabledTapped = false;
      await pumpAt(
        tester,
        buildView(
          step: InvitationOnboardingStep.photoBackup,
          backupEnabled: false,
          remoteAccessReady: true,
          onEnableBackup: () => enabledTapped = true,
        ),
        size: size,
      );

      expect(find.text("Back up your phone's photos?"), findsOneWidget);
      expect(find.textContaining('stay on your Quark at home'), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(const ValueKey('invite_backup_enable')),
      );
      await tester.tap(find.byKey(const ValueKey('invite_backup_enable')));
      await tester.pump();
      expect(enabledTapped, isTrue);

      var openedPhotos = false;
      await pumpAt(
        tester,
        buildView(
          step: InvitationOnboardingStep.photoBackup,
          backupEnabled: true,
          isBackupRunning: true,
          backupStatusText: 'Backing up 12 of 480',
          remoteAccessReady: true,
          onOpenPhotos: () => openedPhotos = true,
        ),
        size: size,
      );

      expect(find.text('Photo backup is on'), findsOneWidget);
      expect(find.text('Backing up 12 of 480'), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const ValueKey('invite_open_photos')),
      );
      await tester.tap(find.byKey(const ValueKey('invite_open_photos')));
      await tester.pump();
      expect(openedPhotos, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports('failed step displays error and next actions', (
    tester,
    size,
  ) async {
    var retried = false;
    var signedIn = false;
    await pumpAt(
      tester,
      buildView(
        step: InvitationOnboardingStep.failed,
        error:
            'This invitation has expired or has already been used. Ask the '
            'person who invited you to send a new invitation.',
        onRetry: () => retried = true,
        onSignIn: () => signedIn = true,
      ),
      size: size,
    );

    expect(find.text("This invitation can't be used"), findsOneWidget);
    expect(
      find.textContaining('expired or has already been used'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('invite_error_retry')));
    await tester.tap(find.byKey(const ValueKey('invite_error_sign_in')));
    await tester.pump();

    expect(retried, isTrue);
    expect(signedIn, isTrue);
    expect(tester.takeException(), isNull);
  });
}
