import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/controllers/remote_access_controller.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Asks for a connection service, starting with [address], and moves the
/// Quark there. With [ownNetwork] it asks for the household's own network.
Future<void> showConnectionServiceDialog(
  BuildContext context,
  RemoteAccessController controller, {
  bool ownNetwork = false,
  String address = '',
}) => showDialog<void>(
  context: context,
  barrierDismissible: false,
  builder: (dialogContext) => ConnectionServiceSwitchDialog(
    controller: controller,
    ownNetwork: ownNetwork,
    address: address,
    onClose: () => Navigator.of(dialogContext).pop(),
  ),
);

/// The package [ConnectionServiceDialog] over [controller] (#5660). It closes
/// once the Quark has switched, and stays open with the reason when it could
/// not.
class ConnectionServiceSwitchDialog extends StatefulWidget {
  /// Creates the dialog.
  const ConnectionServiceSwitchDialog({
    required this.controller,
    required this.onClose,
    this.ownNetwork = false,
    this.address = '',
    super.key,
  });

  /// Moves the Quark.
  final RemoteAccessController controller;

  /// Closes the dialog.
  final VoidCallback onClose;

  /// Whether this joins the household's own network.
  final bool ownNetwork;

  /// The address to start with.
  final String address;

  @override
  State<ConnectionServiceSwitchDialog> createState() =>
      _ConnectionServiceSwitchDialogState();
}

class _ConnectionServiceSwitchDialogState
    extends State<ConnectionServiceSwitchDialog> {
  String? _error;

  Future<void> _submit(String? address, String? key) async {
    setState(() => _error = null);
    final error = widget.ownNetwork
        ? await widget.controller.useOwnNetwork(address: address, key: key)
        : await widget.controller.useService(address!, key: key);
    if (!mounted) return;
    if (error == null) return widget.onClose();
    setState(() => _error = error);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) => ConnectionServiceDialog(
      isOwnNetwork: widget.ownNetwork,
      initialAddress: widget.address,
      isAway: ConnectionController.instance.mode == ConnectionMode.remote,
      isWorking: widget.controller.isWorking,
      error: _error,
      onSubmit: _submit,
      onCancel: widget.onClose,
    ),
  );
}
