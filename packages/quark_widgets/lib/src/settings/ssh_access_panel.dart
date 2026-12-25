import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../models/ssh_key_item.dart';
import '../theme/quark_tokens.dart';
import 'ssh_access_panel/ssh_key_row.dart';

/// SSH access to the Quark: an on/off switch and the public keys allowed to
/// sign in.
///
/// When [unavailableReason] is set, SSH access can't be managed on this
/// Quark, and the reason replaces every control. A spinner replaces them while
/// [isLoading]. While [isWorking] every control is disabled. The panel decides
/// nothing: the caller confirms before turning SSH on, prompts for keys, and
/// composes [error].
///
/// Key prefixes: `ssh_unavailable`, `ssh_enabled_switch`, `ssh_add_key`, and
/// per key `ssh_key_<fingerprint>` and `ssh_remove_key_<fingerprint>`.
///
/// ```dart
/// SshAccessPanel(
///   enabled: status.enabled,
///   keys: keys,
///   onEnabledChanged: controller.setEnabled,
///   onAddKey: promptForKey,
///   onRemoveKey: controller.removeKey,
/// );
/// ```
class SshAccessPanel extends StatelessWidget {
  /// Creates the panel.
  const SshAccessPanel({
    this.enabled = false,
    this.keys = const [],
    this.isLoading = false,
    this.isWorking = false,
    this.error,
    this.unavailableReason,
    this.onEnabledChanged,
    this.onAddKey,
    this.onRemoveKey,
    super.key,
  });

  /// Whether SSH access is on.
  final bool enabled;

  /// The keys allowed to sign in, in order.
  final List<SshKeyItem> keys;

  /// Whether the status is being fetched. Shows a spinner instead of controls.
  final bool isLoading;

  /// Whether a change is in flight. Disables every control.
  final bool isWorking;

  /// A sentence the caller composed about the last failure, or null.
  final String? error;

  /// Why SSH access can't be managed here, or null when it can.
  final String? unavailableReason;

  /// Called with the switch's new value.
  final ValueChanged<bool>? onEnabledChanged;

  /// Called when Add key is tapped.
  final VoidCallback? onAddKey;

  /// Called with a key's fingerprint when its remove button is tapped.
  final ValueChanged<String>? onRemoveKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final reason = unavailableReason;
    final errorText = error;
    final active = !isWorking;

    if (isLoading) {
      return Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: const Center(child: QuarkLoader()),
      );
    }

    if (reason != null) {
      return ListTile(
        key: const ValueKey('ssh_unavailable'),
        leading: const Icon(QuarkIcons.info_outline),
        title: const Text('SSH access'),
        subtitle: Text(reason),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SwitchListTile(
          key: const ValueKey('ssh_enabled_switch'),
          title: const Text('Allow SSH sign-in'),
          subtitle: const Text(
            'Sign in to this Quark as quark over SSH, on port 22',
          ),
          value: enabled,
          onChanged: active ? onEnabledChanged : null,
        ),
        if (errorText != null)
          Padding(
            padding: EdgeInsets.symmetric(horizontal: tokens.spacingMd),
            child: Text(errorText, style: TextStyle(color: tokens.error)),
          ),
        Padding(
          padding: EdgeInsets.all(tokens.spacingMd),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Allowed keys', style: theme.textTheme.titleSmall),
              if (keys.isEmpty)
                Padding(
                  padding: EdgeInsets.symmetric(vertical: tokens.spacingSm),
                  child: Text(
                    'No keys yet. Add a public key, such as the contents of '
                    'id_ed25519.pub.',
                    style: TextStyle(color: tokens.mutedForeground),
                  ),
                ),
              for (final key in keys)
                SshKeyRow(item: key, onRemove: active ? onRemoveKey : null),
              Wrap(
                spacing: tokens.spacingSm,
                runSpacing: tokens.spacingSm,
                children: [
                  OutlinedButton.icon(
                    key: const ValueKey('ssh_add_key'),
                    onPressed: active ? onAddKey : null,
                    icon: const Icon(QuarkIcons.add),
                    label: const Text('Add key'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}
