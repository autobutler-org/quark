import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../models/connection_service_kind.dart';
import '../theme/quark_tokens.dart';

/// Which connection service a Quark's remote access goes through, for an
/// admin, with ways to change it: another service, a private network the
/// household already has, or back to the standard one.
///
/// [onSignIn] is set while the Quark waits for an admin to sign it in to
/// their own network, and shows that step. The panel decides nothing: the
/// caller asks for the address and confirms.
///
/// Key prefixes: `connection_service_current`, `connection_service_switch`,
/// `connection_service_own_network`, `connection_service_standard`,
/// `connection_service_sign_in`.
///
/// ```dart
/// ConnectionServicePanel(
///   kind: ConnectionServiceKind.custom,
///   address: 'connect.example.org',
///   onSwitch: askForAddress,
///   onUseOwnNetwork: askForNetwork,
///   onUseStandard: confirmStandard,
/// );
/// ```
class ConnectionServicePanel extends StatelessWidget {
  /// Creates the panel.
  const ConnectionServicePanel({
    required this.kind,
    this.address,
    this.isWorking = false,
    this.onSwitch,
    this.onUseOwnNetwork,
    this.onUseStandard,
    this.onSignIn,
    super.key,
  });

  /// Whose service is in use.
  final ConnectionServiceKind kind;

  /// The service's host, shown unless [kind] is standard. Null leaves it out.
  final String? address;

  /// Whether a change is in flight. Disables every control.
  final bool isWorking;

  /// Asks for another service's address.
  final VoidCallback? onSwitch;

  /// Asks for the details of the household's own network.
  final VoidCallback? onUseOwnNetwork;

  /// Asks to go back to the standard service. Offered unless [kind] is
  /// already that.
  final VoidCallback? onUseStandard;

  /// Opens the page that signs the Quark in to the household's own network.
  /// Null when it is not waiting for that.
  final VoidCallback? onSignIn;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final caption = TextStyle(color: tokens.secondaryForeground, fontSize: 13);
    final address = this.address;
    final name = switch (kind) {
      ConnectionServiceKind.standard => "Autobutler's service",
      ConnectionServiceKind.custom => address ?? 'Another service',
      ConnectionServiceKind.ownNetwork =>
        address == null
            ? 'Your own private network'
            : 'Your own private network ($address)',
    };
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          spacing: tokens.spacingSm,
          children: [
            Text(
              'Connection service',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            Text(
              'Helps devices find your Quark when they are away from home. It '
              "can't read what you send.",
              style: caption,
            ),
            Row(
              spacing: tokens.spacingSm,
              children: [
                if (isWorking)
                  const QuarkLoader(size: 20)
                else
                  Icon(
                    QuarkIcons.lan_outlined,
                    size: 20,
                    color: tokens.primary,
                  ),
                Expanded(
                  child: Text(
                    name,
                    key: const ValueKey('connection_service_current'),
                  ),
                ),
              ],
            ),
            if (onSignIn != null) ...[
              const Text('Sign your Quark in to your network to finish.'),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: FilledButton(
                  key: const ValueKey('connection_service_sign_in'),
                  onPressed: isWorking ? null : onSignIn,
                  child: const Text('Sign in'),
                ),
              ),
            ],
            Wrap(
              spacing: tokens.spacingSm,
              runSpacing: tokens.spacingSm,
              children: [
                OutlinedButton(
                  key: const ValueKey('connection_service_switch'),
                  onPressed: isWorking ? null : onSwitch,
                  child: const Text('Switch connection service'),
                ),
                OutlinedButton(
                  key: const ValueKey('connection_service_own_network'),
                  onPressed: isWorking ? null : onUseOwnNetwork,
                  child: const Text('Use my own Tailscale network'),
                ),
                if (kind != ConnectionServiceKind.standard)
                  TextButton(
                    key: const ValueKey('connection_service_standard'),
                    onPressed: isWorking ? null : onUseStandard,
                    child: const Text("Go back to Autobutler's service"),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
