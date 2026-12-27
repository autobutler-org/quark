// cspell:ignore opds OPDS KOReader Kobo PocketBook
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_qr_code.dart';
import '../models/opds_setup_models.dart';
import '../theme/quark_tokens.dart';
import 'opds_setup_reveal_dialog/opds_setup_copy_box.dart';

/// One-time app setup dialog showing copyable addresses, a URL-only QR code
/// toggle for phones and tablets, the account username, the one-time app
/// password, and plain-words setup steps: for reading apps (#4921) by default,
/// or for music apps with [DeviceAppCopy.musicApps] (#5424).
///
/// When [credential.password] is null, renders as a read-only setup
/// instructions sheet without a password box. The QR code always encodes only
/// the selected catalog address URL and never includes the password.
///
/// Key prefixes: `opds_setup_address_choice_<kind>_<index>`,
/// `opds_setup_address`, `opds_setup_copy_address`, `opds_setup_qr_toggle`,
/// `opds_setup_qr`, `opds_setup_username`, `opds_setup_copy_username`,
/// `opds_setup_password`, `opds_setup_copy_password`,
/// `opds_setup_guide_tab_<index>`, `opds_setup_guide_steps`,
/// `opds_setup_tls_note`, and `opds_setup_reveal_done`. With another [copy]
/// every key starts with its [DeviceAppCopy.keyPrefix] instead.
///
/// ```dart
/// OpdsSetupRevealDialog(
///   credential: OpdsCreatedCredential(
///     label: 'Kindle Paperwhite',
///     password: 'K7M9-P2XQ-4VN8-R3WT-6BHY',
///     username: 'alice',
///     addresses: [
///       OpdsAddressItem(
///         kind: 'local',
///         label: 'Home Wi-Fi',
///         url: 'https://quark.local/opds',
///       ),
///     ],
///     guides: [
///       OpdsGuideItem(
///         client: 'KOReader',
///         steps: 'Open Search -> OPDS catalog -> + and enter the details.',
///       ),
///     ],
///     tlsNote: 'KOReader works with your home certificate right away.',
///   ),
///   onDone: () => Navigator.of(context).pop(),
/// );
/// ```
class OpdsSetupRevealDialog extends StatefulWidget {
  /// Creates the app setup and one-time password reveal dialog.
  const OpdsSetupRevealDialog({
    required this.credential,
    required this.onDone,
    this.copy = DeviceAppCopy.readingApps,
    this.onCopyAddress,
    this.onCopyUsername,
    this.onCopyPassword,
    this.copyUnavailableReason,
    super.key,
  });

  /// Setup addresses, username, guides, TLS note, and optional one-time
  /// password.
  final OpdsCreatedCredential credential;

  /// Titles, field labels, notes, and key prefix for this kind of app.
  /// Defaults to reading apps.
  final DeviceAppCopy copy;

  /// Called when the user dismisses the dialog.
  final VoidCallback onDone;

  /// Called when the user copies the selected catalog address.
  final Future<void> Function(String text)? onCopyAddress;

  /// Called when the user copies the username.
  final Future<void> Function(String text)? onCopyUsername;

  /// Called when the user copies the one-time password.
  final Future<void> Function(String text)? onCopyPassword;

  /// Optional tooltip explaining why copying is unavailable right now.
  final String? copyUnavailableReason;

  @override
  State<OpdsSetupRevealDialog> createState() => _OpdsSetupRevealDialogState();
}

class _OpdsSetupRevealDialogState extends State<OpdsSetupRevealDialog> {
  int _selectedAddressIndex = 0;
  int _selectedGuideIndex = 0;
  bool _showQr = false;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final cred = widget.credential;
    final copy = widget.copy;
    final prefix = copy.keyPrefix;
    final hasPassword = cred.password != null && cred.password!.isNotEmpty;
    final addresses = cred.addresses;
    final addressIndex = addresses.isEmpty
        ? 0
        : _selectedAddressIndex.clamp(0, addresses.length - 1);
    final selectedAddress = addresses.isEmpty ? null : addresses[addressIndex];
    final guides = cred.guides;
    final guideIndex = guides.isEmpty
        ? 0
        : _selectedGuideIndex.clamp(0, guides.length - 1);
    final selectedGuide = guides.isEmpty ? null : guides[guideIndex];

    return AlertDialog(
      title: Text(hasPassword ? copy.readyTitle : copy.setupTitle),
      scrollable: true,
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (hasPassword && cred.label.isNotEmpty) ...[
              Text(
                'Enter these details in ${cred.label}.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: tokens.secondaryForeground,
                ),
              ),
              SizedBox(height: tokens.spacingMd),
            ],
            if (addresses.length > 1) ...[
              Wrap(
                spacing: tokens.spacingXs,
                runSpacing: tokens.spacingXs,
                children: [
                  for (var i = 0; i < addresses.length; i++)
                    ChoiceChip(
                      mouseCursor: WidgetStateMouseCursor.clickable,
                      key: ValueKey(
                        '${prefix}_address_choice_${addresses[i].kind}_$i',
                      ),
                      label: Text(addresses[i].label),
                      selected: i == addressIndex,
                      onSelected: (_) =>
                          setState(() => _selectedAddressIndex = i),
                    ),
                ],
              ),
              SizedBox(height: tokens.spacingSm),
            ],
            if (selectedAddress != null) ...[
              OpdsSetupCopyBox(
                label: copy.addressLabel,
                value: selectedAddress.url,
                valueKey: ValueKey('${prefix}_address'),
                copyKey: ValueKey('${prefix}_copy_address'),
                onCopy: widget.onCopyAddress,
                copyUnavailableReason: widget.copyUnavailableReason,
              ),
              SizedBox(height: tokens.spacingXs),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  key: ValueKey('${prefix}_qr_toggle'),
                  onPressed: () => setState(() => _showQr = !_showQr),
                  icon: const Icon(QuarkIcons.qr_code),
                  label: Text(
                    _showQr ? 'Hide address QR code' : 'Show address QR code',
                  ),
                ),
              ),
              if (_showQr) ...[
                SizedBox(height: tokens.spacingXs),
                Center(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(tokens.radiusMd),
                    child: QuarkQrCode(
                      key: ValueKey('${prefix}_qr'),
                      data: selectedAddress.url,
                      semanticLabel: copy.qrSemanticLabel,
                      size: 168,
                    ),
                  ),
                ),
                SizedBox(height: tokens.spacingXs),
                Text(
                  copy.qrNote,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: tokens.mutedForeground,
                  ),
                ),
              ],
              SizedBox(height: tokens.spacingMd),
            ],
            if (cred.username.isNotEmpty) ...[
              OpdsSetupCopyBox(
                label: 'Username',
                value: cred.username,
                valueKey: ValueKey('${prefix}_username'),
                copyKey: ValueKey('${prefix}_copy_username'),
                onCopy: widget.onCopyUsername,
                copyUnavailableReason: widget.copyUnavailableReason,
              ),
              SizedBox(height: tokens.spacingMd),
            ],
            if (hasPassword) ...[
              OpdsSetupCopyBox(
                label: copy.passwordLabel,
                value: cred.password!,
                valueKey: ValueKey('${prefix}_password'),
                copyKey: ValueKey('${prefix}_copy_password'),
                onCopy: widget.onCopyPassword,
                copyUnavailableReason: widget.copyUnavailableReason,
                emphasize: true,
              ),
              SizedBox(height: tokens.spacingXs),
              Text(
                copy.passwordNote,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: tokens.secondaryForeground,
                ),
              ),
              SizedBox(height: tokens.spacingMd),
            ],
            if (selectedGuide != null) ...[
              Text(
                'Setup steps',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: tokens.secondaryForeground,
                ),
              ),
              SizedBox(height: tokens.spacingXs),
              Wrap(
                spacing: tokens.spacingXs,
                runSpacing: tokens.spacingXs,
                children: [
                  for (var i = 0; i < guides.length; i++)
                    ChoiceChip(
                      mouseCursor: WidgetStateMouseCursor.clickable,
                      key: ValueKey('${prefix}_guide_tab_$i'),
                      label: Text(guides[i].client),
                      selected: i == guideIndex,
                      onSelected: (_) =>
                          setState(() => _selectedGuideIndex = i),
                    ),
                ],
              ),
              SizedBox(height: tokens.spacingSm),
              Container(
                padding: EdgeInsets.all(tokens.spacingSm),
                decoration: BoxDecoration(
                  color: tokens.input,
                  borderRadius: BorderRadius.circular(tokens.radiusMd),
                  border: Border.all(color: tokens.border),
                ),
                child: Text(
                  selectedGuide.steps,
                  key: ValueKey('${prefix}_guide_steps'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: tokens.foreground,
                  ),
                ),
              ),
            ],
            if (cred.tlsNote.isNotEmpty) ...[
              SizedBox(height: tokens.spacingMd),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    QuarkIcons.info_outline,
                    size: 18,
                    color: tokens.mutedForeground,
                  ),
                  SizedBox(width: tokens.spacingXs),
                  Expanded(
                    child: Text(
                      cred.tlsNote,
                      key: ValueKey('${prefix}_tls_note'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: tokens.mutedForeground,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
      actions: [
        FilledButton(
          key: ValueKey('${prefix}_reveal_done'),
          onPressed: widget.onDone,
          child: const Text('Done'),
        ),
      ],
    );
  }
}
