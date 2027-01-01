import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_loader.dart';
import '../core/quark_step_indicator.dart';
import '../theme/quark_tokens.dart';
import 'invitation_onboarding_view/invitation_backup_step.dart';
import 'invitation_onboarding_view/invitation_code_step.dart';
import 'invitation_onboarding_view/invitation_password_step.dart';
import 'invitation_onboarding_view/invitation_phrase_step.dart';

/// Where the invited family member is in their first-minute setup (#4450).
enum InvitationOnboardingStep {
  /// Entering or pasting an invitation link or code manually.
  enterCode,

  /// Connecting to the Quark and checking that the invitation is still valid.
  connecting,

  /// Choosing a password for the invited account (step 1).
  password,

  /// Writing down or saving the 16-word recovery phrase (step 2).
  recoveryPhrase,

  /// Turning on phone photo backup with one tap (step 3, phones only).
  photoBackup,

  /// The invitation could not be used (expired, already used, invalid, or
  /// unreachable).
  failed,
}

/// The invited family member's first-minute onboarding flow (#4450): one clear
/// step at a time with plain language and no technical jargon, from opening an
/// invitation link or code to choosing a password, saving recovery words, and
/// turning on phone photo backup before landing in Photos.
///
/// Every state is an input from the caller; error copy is composed by the app
/// through `Errors`.
///
/// Key prefixes: `invite_step_indicator`, `invite_code_input`,
/// `invite_code_submit`, `invite_code_back`, `invite_password_field`,
/// `invite_confirm_password_field`, `invite_password_submit`,
/// `invite_phrase_copy`, `invite_phrase_save`, `invite_phrase_save_status`,
/// `invite_phrase_save_error`, `invite_phrase_ack`, `invite_phrase_continue`,
/// `invite_backup_enable`, `invite_backup_skip`, `invite_backup_progress`,
/// `invite_open_photos`, `invite_error_sign_in`, and `invite_error_retry`.
///
/// ```dart
/// InvitationOnboardingView(
///   step: controller.step,
///   username: controller.username ?? '',
///   quarkName: controller.quarkName,
///   onSubmitCode: controller.submitCodeInput,
///   onSubmitPassword: controller.submitPassword,
///   onAcknowledgedChanged: controller.setPhraseAcknowledged,
///   onContinueFromPhrase: controller.continueFromPhrase,
///   onEnableBackup: enableBackup,
///   onSkipBackup: controller.skipPhotoBackup,
///   onOpenPhotos: controller.openPhotos,
///   onSignIn: () => context.go(AppRoutes.login),
/// );
/// ```
class InvitationOnboardingView extends StatelessWidget {
  /// Creates the onboarding view for [step].
  const InvitationOnboardingView({
    required this.step,
    required this.onSubmitCode,
    required this.onSubmitPassword,
    required this.onAcknowledgedChanged,
    required this.onContinueFromPhrase,
    required this.onEnableBackup,
    required this.onSkipBackup,
    required this.onOpenPhotos,
    required this.onSignIn,
    this.username = '',
    this.quarkName,
    this.recoveryPhrase = '',
    this.phraseAcknowledged = false,
    this.showPhotoBackupStep = true,
    this.isSubmitting = false,
    this.error,
    this.backupEnabled = false,
    this.isBackupRunning = false,
    this.backupStatusText,
    this.backupError,
    this.remoteAccessReady = false,
    this.onCopyPhrase,
    this.onSavePhrase,
    this.isSavingPhrase = false,
    this.savePhraseMessage,
    this.savePhraseError,
    this.onRetry,
    super.key,
  });

  /// Which screen of the onboarding flow is showing.
  final InvitationOnboardingStep step;

  /// The invited person's username, once checked.
  final String username;

  /// The name of the household Quark being joined, when known.
  final String? quarkName;

  /// The 16-word recovery phrase shown on [InvitationOnboardingStep.recoveryPhrase].
  final String recoveryPhrase;

  /// Whether the user checked the recovery phrase acknowledgement box.
  final bool phraseAcknowledged;

  /// Whether the step indicator includes the phone photo-backup step.
  final bool showPhotoBackupStep;

  /// Whether the active step's request is currently in flight.
  final bool isSubmitting;

  /// Plain-language error message composed by the app, or null.
  final String? error;

  /// Whether phone photo backup has been turned on in step 3.
  final bool backupEnabled;

  /// Whether a backup run is currently copying photos.
  final bool isBackupRunning;

  /// Plain-language progress line while or after photo backup runs.
  final String? backupStatusText;

  /// Plain-language error if turning on photo backup failed.
  final String? backupError;

  /// Whether automatic per-device remote access setup is ready.
  final bool remoteAccessReady;

  /// Called when the person submits a pasted invitation link or code.
  final ValueChanged<String> onSubmitCode;

  /// Called when the person submits their chosen password.
  final ValueChanged<String> onSubmitPassword;

  /// Called when the recovery phrase checkbox is toggled.
  final ValueChanged<bool> onAcknowledgedChanged;

  /// Called when Continue is tapped after saving the recovery phrase.
  final VoidCallback onContinueFromPhrase;

  /// Called to copy the recovery phrase to the clipboard.
  final VoidCallback? onCopyPhrase;

  /// Called to save the recovery phrase as a plain-text file.
  final VoidCallback? onSavePhrase;

  /// Whether saving the recovery phrase to a file is in progress.
  final bool isSavingPhrase;

  /// Confirmation text shown only when the caller knows the phrase was saved.
  final String? savePhraseMessage;

  /// Plain-language error composed by the caller if saving the phrase failed.
  final String? savePhraseError;

  /// Called when the person taps Turn on photo backup.
  final VoidCallback onEnableBackup;

  /// Called when the person taps Not now on photo backup.
  final VoidCallback onSkipBackup;

  /// Called when the person taps Go to Photos after turning on backup.
  final VoidCallback onOpenPhotos;

  /// Goes to the sign-in screen.
  final VoidCallback onSignIn;

  /// Optional retry action shown on [InvitationOnboardingStep.failed].
  final VoidCallback? onRetry;

  List<String> get _steps => showPhotoBackupStep
      ? const ['Password', 'Recovery words', 'Photo backup']
      : const ['Password', 'Recovery words'];

  int? get _stepIndex => switch (step) {
    InvitationOnboardingStep.password => 0,
    InvitationOnboardingStep.recoveryPhrase => 1,
    InvitationOnboardingStep.photoBackup => showPhotoBackupStep ? 2 : 1,
    _ => null,
  };

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final stepIndex = _stepIndex;

    if (step == InvitationOnboardingStep.connecting) {
      final target = quarkName != null && quarkName!.isNotEmpty
          ? quarkName!
          : 'your Quark';
      return EmptyStateWidget(
        icon: QuarkIcons.smartphone,
        headline: 'Connecting to $target',
        subtext: 'Keep this phone on the same Wi-Fi as your Quark.',
        action: const QuarkLoader(size: 32),
      );
    }

    if (step == InvitationOnboardingStep.failed) {
      return EmptyStateWidget(
        icon: QuarkIcons.error_outline,
        headline: "This invitation can't be used",
        subtext: error,
        action: Wrap(
          spacing: tokens.spacingSm,
          runSpacing: tokens.spacingSm,
          alignment: WrapAlignment.center,
          children: [
            if (onRetry != null)
              OutlinedButton(
                key: const ValueKey('invite_error_retry'),
                onPressed: onRetry,
                child: const Text('Try again'),
              ),
            FilledButton(
              key: const ValueKey('invite_error_sign_in'),
              onPressed: onSignIn,
              child: const Text('Sign in'),
            ),
          ],
        ),
      );
    }

    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacingLg,
          vertical: tokens.spacingXl,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (stepIndex != null) ...[
                QuarkStepIndicator(
                  key: const ValueKey('invite_step_indicator'),
                  steps: _steps,
                  currentIndex: stepIndex,
                ),
                SizedBox(height: tokens.spacingLg),
              ],
              switch (step) {
                InvitationOnboardingStep.enterCode => InvitationCodeStep(
                  isSubmitting: isSubmitting,
                  error: error,
                  onSubmit: onSubmitCode,
                  onBackToSignIn: onSignIn,
                ),
                InvitationOnboardingStep.password => InvitationPasswordStep(
                  username: username,
                  quarkName: quarkName,
                  isSubmitting: isSubmitting,
                  error: error,
                  onSubmit: onSubmitPassword,
                ),
                InvitationOnboardingStep.recoveryPhrase => InvitationPhraseStep(
                  phrase: recoveryPhrase,
                  acknowledged: phraseAcknowledged,
                  isSubmitting: isSubmitting,
                  onAcknowledgedChanged: onAcknowledgedChanged,
                  onContinue: onContinueFromPhrase,
                  onCopyPhrase: onCopyPhrase,
                  onSavePhrase: onSavePhrase,
                  isSavingPhrase: isSavingPhrase,
                  savePhraseMessage: savePhraseMessage,
                  savePhraseError: savePhraseError,
                ),
                InvitationOnboardingStep.photoBackup => InvitationBackupStep(
                  isEnabling: isSubmitting,
                  backupEnabled: backupEnabled,
                  isBackupRunning: isBackupRunning,
                  backupStatusText: backupStatusText,
                  backupError: backupError,
                  remoteAccessReady: remoteAccessReady,
                  onEnableBackup: onEnableBackup,
                  onSkip: onSkipBackup,
                  onOpenPhotos: onOpenPhotos,
                ),
                InvitationOnboardingStep.connecting ||
                InvitationOnboardingStep.failed => const SizedBox.shrink(),
              },
            ],
          ),
        ),
      ),
    );
  }
}
