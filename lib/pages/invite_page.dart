import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/invite_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/recovery_phrase_file.dart';
import 'package:quark/widgets/device_upload_picker.dart';
import 'package:quark/widgets/settings/ask_for_mobile_data_backup.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The invited family member's first-minute onboarding page (#4450): reached
/// from an invitation QR code (`quark://app/invite?...`), a web invitation
/// link (`/invite?c=...`), or **Have an invitation?** on the sign-in screen.
///
/// Thin composition over [InviteController] and [InvitationOnboardingView].
class InvitePage extends StatefulWidget {
  /// Creates the invitation onboarding page for [uri].
  const InvitePage({
    required this.uri,
    this.controller,
    this.savePhraseBytes,
    this.isWeb = kIsWeb,
    this.now,
    super.key,
  });

  /// The route URI that opened this page.
  final Uri uri;

  /// Optional controller override for tests.
  final InviteController? controller;

  /// Optional byte saver override for tests.
  final RecoveryPhraseByteSaver? savePhraseBytes;

  /// Whether this build runs on the web; injectable for tests.
  final bool isWeb;

  /// Optional clock override for deterministic file dates in tests.
  final DateTime Function()? now;

  @override
  State<InvitePage> createState() => _InvitePageState();
}

class _InvitePageState extends State<InvitePage> {
  late final InviteController _controller =
      widget.controller ?? InviteController(uri: widget.uri);

  bool _savingPhrase = false;
  String? _savePhraseMessage;
  String? _savePhraseError;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onChanged);
    _controller.start();
  }

  @override
  void dispose() {
    _controller.removeListener(_onChanged);
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (_controller.finished && mounted) {
      context.go(_controller.landingRoute);
    }
  }

  Future<void> _savePhraseToFile() async {
    final phrase = _controller.recoveryPhrase;
    if (_savingPhrase || phrase.isEmpty) return;
    setState(() {
      _savingPhrase = true;
      _savePhraseMessage = null;
      _savePhraseError = null;
    });
    try {
      final outcome = await saveRecoveryPhraseFile(
        phrase: phrase,
        username: _controller.username,
        savedAt: widget.now?.call(),
        isWeb: widget.isWeb,
        saveBytes: widget.savePhraseBytes,
      );
      if (!mounted) return;
      setState(() {
        _savingPhrase = false;
        _savePhraseMessage = outcome == RecoveryPhraseSaveOutcome.saved
            ? recoveryPhraseSavedMessage
            : null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _savingPhrase = false;
        _savePhraseError = recoveryPhraseSaveError(error);
      });
    }
  }

  Future<UploadTarget?> _pickDevice(
    List<UploadTarget> targets,
    UploadTarget initial,
    String? notice,
  ) {
    return showDeviceUploadPicker(
      context,
      targets,
      initial: initial,
      notice: notice,
    );
  }

  void _signIn() => context.go(AppRoutes.login);

  String? _errorForStep() {
    final error = _controller.error;
    if (error == null) return null;
    return switch (_controller.step) {
      InvitationOnboardingStep.password => Errors.message(
        error,
        'create your account',
      ),
      InvitationOnboardingStep.recoveryPhrase => Errors.message(
        error,
        'finish signing in',
      ),
      _ => Errors.message(error, 'open your invitation'),
    };
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: const ValueKey('invite_page'),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: _controller,
          builder: (context, _) {
            final backupError = _controller.backupError;
            return InvitationOnboardingView(
              step: _controller.step,
              username: _controller.username ?? '',
              quarkName: _controller.quarkName,
              recoveryPhrase: _controller.recoveryPhrase,
              phraseAcknowledged: _controller.phraseAcknowledged,
              showPhotoBackupStep: _controller.showPhotoBackupStep,
              isSubmitting: _controller.isSubmitting,
              error: _errorForStep(),
              backupEnabled: _controller.backupEnabled,
              isBackupRunning: _controller.isBackupRunning,
              backupStatusText: _controller.backupStatusText,
              backupError: backupError == null
                  ? null
                  : Errors.message(backupError, 'turn on photo backup'),
              remoteAccessReady: _controller.remoteAccessReady,
              onSubmitCode: _controller.submitCodeInput,
              onSubmitPassword: _controller.submitPassword,
              onAcknowledgedChanged: _controller.setPhraseAcknowledged,
              onContinueFromPhrase: _controller.continueFromPhrase,
              onCopyPhrase: _controller.recoveryPhrase.isEmpty
                  ? null
                  : () => copyToClipboard(
                      context,
                      _controller.recoveryPhrase,
                      message: 'Recovery words copied to clipboard',
                    ),
              onSavePhrase: _controller.recoveryPhrase.isEmpty
                  ? null
                  : _savePhraseToFile,
              isSavingPhrase: _savingPhrase,
              savePhraseMessage: _savePhraseMessage,
              savePhraseError: _savePhraseError,
              onEnableBackup: () => _controller.enablePhotoBackup(
                pick: _pickDevice,
                askMobileData: () => askForMobileDataBackup(this.context),
              ),
              onSkipBackup: _controller.skipPhotoBackup,
              onOpenPhotos: _controller.openPhotos,
              onSignIn: _signIn,
              onRetry: _controller.canRetry ? _controller.retry : null,
            );
          },
        ),
      ),
    );
  }
}
