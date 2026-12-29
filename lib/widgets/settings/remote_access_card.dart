import 'dart:async';

import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/remote_access_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/services/remote_access_service.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/settings/help_support_card.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:url_launcher/url_launcher.dart';

/// The Remote access card on Settings › Network (#4152): the Quark's
/// remote access [status] as the package [RemoteAccessPanel] shows it, with
/// the app's own error copy from [Errors], and the Quark's support ID
/// (#4543) copied through the app's clipboard.
///
/// While the phones have to pair again, a note above says how (#5903).
///
/// Keys: those of [RemoteAccessPanel], and
/// `remote_access_phones_need_pairing`.
class RemoteAccessCard extends StatelessWidget {
  /// Creates the card.
  const RemoteAccessCard({
    required this.status,
    required this.isLoading,
    required this.isWorking,
    required this.error,
    required this.disconnected,
    required this.isAdmin,
    required this.onRetry,
    required this.onSetUp,
    required this.onTurnOff,
    required this.onTryAgain,
    this.onGetHelp = openSupportPage,
    super.key,
  });

  /// The last status read, or null before the first.
  final RemoteAccessStatus? status;

  /// Whether the status is being read.
  final bool isLoading;

  /// Whether turning remote access on or off is in flight.
  final bool isWorking;

  /// Why the status could not be read, or null.
  final String? error;

  /// Whether the Quark is unreachable, which the page banner explains, so
  /// the card says so in a word instead of repeating [error].
  final bool disconnected;

  /// Whether the user may turn remote access on or off.
  final bool isAdmin;

  /// Reads the status again.
  final VoidCallback onRetry;

  /// Opens the setup sheet.
  final VoidCallback onSetUp;

  /// Asks to turn remote access off for everyone.
  final VoidCallback onTurnOff;

  /// Turns remote access on again after it failed to connect.
  final VoidCallback onTryAgain;

  /// Opens help while remote access is failing. The support page by
  /// default, in the browser, so the failure stays on screen (#2902).
  final VoidCallback onGetHelp;

  /// Opens [HelpSupportCard.supportUrl] in the browser.
  static void openSupportPage() => unawaited(
    launchUrl(
      Uri.parse(HelpSupportCard.supportUrl),
      mode: LaunchMode.externalApplication,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final error = this.error;
    final tokens = QuarkTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (status?.phonesNeedPairing ?? false)
          const QuarkInfoNote(
            key: ValueKey('remote_access_phones_need_pairing'),
            text: Errors.phonesNeedPairing,
          ),
        RemoteAccessPanel(
          state: RemoteAccessController.stateOf(status),
          isAdmin: isAdmin,
          isLoading: isLoading,
          isWorking: isWorking,
          error: error == null
              ? null
              : (disconnected ? quarkDisconnectedShort : error),
          unavailableReason: RemoteAccessController.unavailableReasonOf(status),
          failure: Errors.remoteAccessFailing,
          failureSteps: Errors.remoteAccessFailingSteps,
          onRetry: onRetry,
          onSetUp: onSetUp,
          onTurnOff: onTurnOff,
          onTryAgain: onTryAgain,
          onGetHelp: onGetHelp,
          household: status?.household,
          nodeName: status?.nodeName,
          onCopySupportId: (text) => copyToClipboard(context, text),
          copyUnavailableReason: clipboardUnavailableReason,
        ),
        if (!isLoading) ...[
          SizedBox(height: tokens.spacingXs),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              key: const ValueKey('remote_access_privacy_link'),
              onPressed: () => GoRouter.maybeOf(
                context,
              )?.push(AppRoutes.privacySection('security')),
              icon: const Icon(QuarkIcons.shield_outlined, size: 18),
              label: const Text('Remote access privacy & security'),
            ),
          ),
        ],
      ],
    );
  }
}
