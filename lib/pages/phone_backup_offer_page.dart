import 'dart:async';

import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/phone_backup_offer_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/device_upload_picker.dart';
import 'package:quark/widgets/settings/ask_for_mobile_data_backup.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Offers to turn on phone backup, once, after the first sign-in on a phone
/// (#5571): the same step an invited person sees. **Not now** goes on to
/// where signing in was headed.
///
/// The router opens it while [PhoneBackupOfferController.isOfferDue]. Having
/// been shown is what counts as offered, so leaving it any other way does not
/// bring it back; Photos keeps a card for later.
class PhoneBackupOfferPage extends StatefulWidget {
  /// Creates the page. [from] is where signing in was headed.
  const PhoneBackupOfferPage({this.from, this.controller, super.key});

  /// Where **Not now** goes, null for the account's landing page.
  final String? from;

  /// The controller to use instead of [PhoneBackupOfferController.instance].
  final PhoneBackupOfferController? controller;

  @override
  State<PhoneBackupOfferPage> createState() => _PhoneBackupOfferPageState();
}

class _PhoneBackupOfferPageState extends State<PhoneBackupOfferPage> {
  late final PhoneBackupOfferController _controller =
      widget.controller ?? PhoneBackupOfferController.instance;

  @override
  void initState() {
    super.initState();
    // After the frame: this re-runs the router's gate, which is what is
    // building this page.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => unawaited(_controller.markOffered()),
    );
  }

  void _turnOn() => unawaited(
    _controller.turnOn(
      pick: (targets, initial, notice) => showDeviceUploadPicker(
        context,
        targets,
        initial: initial,
        notice: notice,
      ),
      askMobileData: () => askForMobileDataBackup(context),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: const ValueKey('phone_backup_offer_page'),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: ListenableBuilder(
                listenable: _controller,
                builder: (context, _) => InvitationBackupStep(
                  isEnabling: _controller.isTurningOn,
                  backupEnabled: _controller.isEnabled,
                  isBackupRunning: _controller.isRunning,
                  backupStatusText: _controller.statusText,
                  backupError: _controller.error == null
                      ? null
                      : Errors.message(
                          _controller.error,
                          'turn on photo backup',
                        ),
                  onEnableBackup: _turnOn,
                  onSkip: () => context.go(destinationAfterSignIn(widget.from)),
                  onOpenPhotos: () => context.go(AppRoutes.photos),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
