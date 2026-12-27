import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/connection_service_address.dart';
import '../theme/quark_tokens.dart';

/// Asks an admin for the connection service their Quark should use: an
/// address and, when whoever runs it gave one out, a key.
///
/// With [isOwnNetwork] it asks for a private network the household already
/// has instead, where the address is optional too. An address is read by
/// [ConnectionServiceAddress], so what a QR code holds can be pasted as it
/// is. The dialog stays open while [isWorking] and shows [error]; the caller
/// pops it.
///
/// Key prefixes: `connection_service_address`, `connection_service_key`,
/// `connection_service_error`, `connection_service_away`,
/// `connection_service_cancel`, `connection_service_confirm`.
///
/// ```dart
/// ConnectionServiceDialog(
///   onCancel: close,
///   onSubmit: (address, key) => controller.useService(address!, key),
/// );
/// ```
class ConnectionServiceDialog extends StatefulWidget {
  /// Creates the dialog.
  const ConnectionServiceDialog({
    required this.onSubmit,
    required this.onCancel,
    this.isOwnNetwork = false,
    this.initialAddress = '',
    this.isAway = false,
    this.isWorking = false,
    this.error,
    super.key,
  });

  /// Called with the address, null when an own network's was left empty, and
  /// the key, null when left empty.
  final void Function(String? address, String? key) onSubmit;

  /// Closes the dialog without changing anything.
  final VoidCallback onCancel;

  /// Whether this joins a network the household already has.
  final bool isOwnNetwork;

  /// The address to start with, such as one from a scanned QR code.
  final String initialAddress;

  /// Whether this device is away from home now, where switching cuts its own
  /// connection. Shows a warning.
  final bool isAway;

  /// Whether the change is in flight. Disables every control.
  final bool isWorking;

  /// Why the last try failed, in the caller's words, or null.
  final String? error;

  @override
  State<ConnectionServiceDialog> createState() =>
      ConnectionServiceDialogState();
}

/// The state of [ConnectionServiceDialog]: what is being typed.
class ConnectionServiceDialogState extends State<ConnectionServiceDialog> {
  late final TextEditingController _address = TextEditingController(
    text: widget.initialAddress,
  );
  final TextEditingController _key = TextEditingController();

  @override
  void dispose() {
    _address.dispose();
    _key.dispose();
    super.dispose();
  }

  bool get _canSubmit =>
      !widget.isWorking &&
      (_address.text.trim().isEmpty
          ? widget.isOwnNetwork
          : ConnectionServiceAddress.parse(_address.text) != null);

  void _submit() {
    if (!_canSubmit) return;
    final key = _key.text.trim();
    widget.onSubmit(
      ConnectionServiceAddress.parse(_address.text),
      key.isEmpty ? null : key,
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final own = widget.isOwnNetwork;
    final error = widget.error;
    return AlertDialog(
      scrollable: true,
      title: Text(
        own ? 'Use my own Tailscale network' : 'Switch connection service',
      ),
      content: ListenableBuilder(
        listenable: _address,
        builder: (context, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          spacing: tokens.spacingMd,
          children: [
            Text(
              own
                  ? 'Your Quark joins the network you already use, and devices '
                        'on it can reach your Quark. You add and remove '
                        'devices there, not here.'
                  : 'Enter the web address you were given, or scan its QR code '
                        "with your phone's camera. Phones update themselves "
                        'the next time they open Quark on your home Wi‑Fi.',
            ),
            if (widget.isAway)
              Text(
                "You're away from home. Switching ends this connection, and "
                'you may not get back in until you are home.',
                key: const ValueKey('connection_service_away'),
                style: TextStyle(color: tokens.warning),
              ),
            TextField(
              key: const ValueKey('connection_service_address'),
              controller: _address,
              enabled: !widget.isWorking,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.next,
              decoration: InputDecoration(
                labelText: own ? 'Server address (optional)' : 'Web address',
                hintText: 'https://connect.example.org',
                helperText: own
                    ? 'Leave this empty unless you run your own server.'
                    : null,
                helperMaxLines: 3,
                errorText:
                    _address.text.trim().isEmpty ||
                        ConnectionServiceAddress.parse(_address.text) != null
                    ? null
                    : 'Enter an address that starts with https://',
                errorMaxLines: 3,
              ),
            ),
            TextField(
              key: const ValueKey('connection_service_key'),
              controller: _key,
              enabled: !widget.isWorking,
              autocorrect: false,
              enableSuggestions: false,
              obscureText: true,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: 'Key (optional)',
                helperText: own
                    ? 'Without a key, you sign your Quark in on the next step.'
                    : 'Only if whoever runs the service gave you one.',
                helperMaxLines: 3,
              ),
            ),
            if (error != null)
              Text(
                error,
                key: const ValueKey('connection_service_error'),
                style: TextStyle(color: tokens.error),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('connection_service_cancel'),
          onPressed: widget.isWorking ? null : widget.onCancel,
          child: const Text('Cancel'),
        ),
        ListenableBuilder(
          listenable: _address,
          builder: (context, _) => FilledButton(
            key: const ValueKey('connection_service_confirm'),
            onPressed: _canSubmit ? _submit : null,
            child: widget.isWorking
                ? const QuarkLoader(size: 20)
                : Text(own ? 'Connect' : 'Switch'),
          ),
        ),
      ],
    );
  }
}
