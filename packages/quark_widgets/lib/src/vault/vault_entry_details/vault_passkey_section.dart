import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_detail_row.dart';
import '../../core/quark_tint_badge.dart';
import '../../models/vault_entry_item.dart';
import '../../theme/quark_tokens.dart';

/// Read-only WebAuthn passkey details shown inside `VaultEntryDetails`
/// (#3206): relying party, user account, algorithm, creation date, and synced
/// badge. Never displays the private key.
///
/// Key prefixes: `vault_passkey_section` on the section container, and
/// `vault_passkey_synced_badge` on the synced badge when
/// [VaultPasskeyInfo.synced] is true.
class VaultPasskeySection extends StatelessWidget {
  /// Creates the passkey details section for [passkey].
  const VaultPasskeySection({required this.passkey, super.key});

  /// Display metadata for the passkey.
  final VaultPasskeyInfo passkey;

  String get _relyingParty =>
      passkey.rpName.isNotEmpty && passkey.rpName != passkey.rpId
      ? '${passkey.rpName} (${passkey.rpId})'
      : passkey.rpId;

  String get _userLabel {
    if (passkey.userDisplayName.isNotEmpty &&
        passkey.userName.isNotEmpty &&
        passkey.userDisplayName != passkey.userName) {
      return '${passkey.userDisplayName} (${passkey.userName})';
    }
    return passkey.userDisplayName.isNotEmpty
        ? passkey.userDisplayName
        : passkey.userName;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final userLabel = _userLabel;
    return Column(
      key: const ValueKey('vault_passkey_section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(vertical: tokens.spacingSm),
          child: Divider(color: tokens.border, height: 1),
        ),
        Padding(
          padding: EdgeInsets.only(bottom: tokens.spacingXs),
          child: Row(
            children: [
              Icon(QuarkIcons.key, size: 18, color: tokens.foreground),
              SizedBox(width: tokens.spacingXs),
              Flexible(
                child: Text(
                  'Passkey',
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: tokens.foreground,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (passkey.synced) ...[
                SizedBox(width: tokens.spacingSm),
                QuarkTintBadge(
                  key: const ValueKey('vault_passkey_synced_badge'),
                  label: 'Synced',
                  color: tokens.success,
                  dense: true,
                  semanticLabel: 'Synced passkey',
                ),
              ],
            ],
          ),
        ),
        QuarkDetailRow(
          label: 'Relying party',
          value: _relyingParty,
          selectable: true,
        ),
        if (userLabel.isNotEmpty)
          QuarkDetailRow(
            label: 'Passkey user',
            value: userLabel,
            selectable: true,
          ),
        QuarkDetailRow(
          label: 'Algorithm',
          value: passkey.algorithmLabel,
          selectable: true,
        ),
        if (passkey.createdAt.isNotEmpty)
          QuarkDetailRow(
            label: 'Created',
            value: passkey.createdAt,
            selectable: true,
          ),
      ],
    );
  }
}
