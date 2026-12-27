import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/remote_access_controller.dart';
import 'package:quark/services/remote_access_service.dart';
import 'package:quark/widgets/settings/connection_service_switch_dialog.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:url_launcher/url_launcher.dart';

/// The Connection service card under Remote access on Settings › Network
/// (#5660), for an admin: whose service the Quark's remote access goes
/// through, as the package [ConnectionServicePanel] shows it, and moving it
/// to another.
///
/// Takes no space on a Quark that does not say which service it uses, or
/// where remote access can't be managed.
///
/// Keys: those of [ConnectionServicePanel] and [ConnectionServiceDialog], and
/// `connection_service_standard_confirm`.
class ConnectionServiceCard extends StatelessWidget {
  /// Creates the card over [controller].
  const ConnectionServiceCard({
    required this.controller,
    this.openSignIn = _openInBrowser,
    super.key,
  });

  /// Where the Quark's remote access state comes from.
  final RemoteAccessController controller;

  /// Opens the page that signs the Quark in, in the browser unless a test
  /// passes its own.
  final ValueChanged<Uri> openSignIn;

  static void _openInBrowser(Uri uri) =>
      unawaited(launchUrl(uri, mode: LaunchMode.externalApplication));

  Future<void> _useStandard(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => ConfirmDeleteDialog(
        title: "Go back to Autobutler's service?",
        body:
            'Phones update themselves the next time they open Quark on your '
            "home Wi‑Fi. Until then, they can't reach it away from home.",
        keyPrefix: 'connection_service_standard',
        confirmLabel: 'Go back',
        destructive: false,
        onConfirm: () => Navigator.of(dialogContext).pop(true),
        onCancel: () => Navigator.of(dialogContext).pop(false),
      ),
    );
    if (confirmed != true) return;
    final error = await controller.useStandardService();
    if (error != null) {
      messenger.showSnackBar(SnackBar(content: Text(error)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = controller.status;
    final mode = status?.mode;
    if (status == null || !status.available || mode == null) {
      return const SizedBox.shrink();
    }
    final signIn = Uri.tryParse(status.authUrl ?? '');
    return Padding(
      padding: EdgeInsets.only(top: QuarkTokens.of(context).spacingMd),
      child: ConnectionServicePanel(
        kind: switch (mode) {
          RemoteAccessMode.autobutler => ConnectionServiceKind.standard,
          RemoteAccessMode.customHeadscale => ConnectionServiceKind.custom,
          RemoteAccessMode.customTailnet => ConnectionServiceKind.ownNetwork,
        },
        address: Uri.tryParse(status.controlUrl ?? '')?.host,
        isWorking: controller.isWorking,
        onSwitch: () => showConnectionServiceDialog(context, controller),
        onUseOwnNetwork: () =>
            showConnectionServiceDialog(context, controller, ownNetwork: true),
        onUseStandard: () => _useStandard(context),
        // The address comes from the service, so nothing but a web page opens.
        onSignIn: signIn != null && signIn.scheme == 'https'
            ? () => openSignIn(signIn)
            : null,
      ),
    );
  }
}
