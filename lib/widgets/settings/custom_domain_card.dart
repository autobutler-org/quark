import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/custom_domain_controller.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Admin custom-domain card on Quark admin › Network (#1558): connects
/// [CustomDomainController] to the package [QuarkCustomDomainCard], copying
/// CNAME record values through the app clipboard and surfacing feedback.
///
/// Renders nothing when the connected Quark does not support the endpoint
/// ([CustomDomainController.isSupported] is false).
///
/// Keys: those of [QuarkCustomDomainCard].
class CustomDomainCard extends StatelessWidget {
  /// Creates the card backed by [controller].
  const CustomDomainCard({
    required this.controller,
    required this.disconnected,
    super.key,
  });

  /// Owns the custom-domain state and API calls.
  final CustomDomainController controller;

  /// Whether the Quark is unreachable, which the page banner already explains.
  final bool disconnected;

  Future<void> _save(BuildContext context, String domain) async {
    final messenger = ScaffoldMessenger.of(context);
    final error = await controller.save(domain);
    if (!context.mounted) return;
    if (error == null) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Custom domain saved')),
      );
    }
  }

  Future<void> _clear(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final error = await controller.clearDomain();
    if (!context.mounted) return;
    if (error == null) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Custom domain cleared')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        if (!controller.isSupported) return const SizedBox.shrink();
        final status = controller.status;
        final error = controller.error;
        final tokens = QuarkTokens.of(context);
        return Padding(
          padding: EdgeInsets.only(top: tokens.spacingMd),
          child: QuarkCustomDomainCard(
            status: controller.verificationStatus,
            domain: status?.domain ?? '',
            cnameTarget: status?.cnameTarget,
            resolvedTarget: status?.resolvedTarget,
            statusDetail: status?.error,
            isLoading: controller.isLoading && status == null,
            isSaving: controller.isSaving,
            isChecking: controller.isChecking,
            error: error == null
                ? null
                : (disconnected ? quarkDisconnectedShort : error),
            onRetry: () => unawaited(controller.load()),
            onSave: (domain) => unawaited(_save(context, domain)),
            onClear: () => unawaited(_clear(context)),
            onCheckDns: () => unawaited(controller.checkDns()),
            onCopy: (text) => copyToClipboard(context, text),
            copyUnavailableReason: clipboardUnavailableReason,
          ),
        );
      },
    );
  }
}
