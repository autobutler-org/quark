// cspell:ignore EFGH IJKL MNOP

import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/copy_button.dart';
import '../core/quark_detail_row.dart';
import '../core/quark_loader.dart';
import '../core/quark_qr_code.dart';
import '../models/connect_device_info.dart';
import '../theme/quark_tokens.dart';

/// Connect a device (#3217): where the Quark is, a QR code and a link that
/// open it there with no typing, its ID to compare, and a note to send the
/// household.
///
/// Typing an address invites a typo or a lookalike, and a lookalike server can
/// collect a password. So the panel gives the one right address three ways —
/// the address itself, a code to scan, and a link to copy — and the Quark's ID
/// with what to do if a device ever shows another. The link holds the address
/// and the ID only, nothing that signs anyone in.
///
/// Loading and [error] are inputs; [onCopy] does the copying and confirms it.
///
/// Key prefixes: `connect_device_retry`, `connect_device_qr`,
/// `connect_device_address`, `connect_device_address_copy`,
/// `connect_device_link`, `connect_device_link_copy`, `connect_device_id`,
/// and `connect_device_note_copy`.
///
/// ```dart
/// ConnectDevicePanel(
///   info: controller.info,
///   isLoading: controller.isLoading,
///   error: controller.error == null
///       ? null
///       : Errors.message(controller.error, 'load how to connect to your Quark'),
///   onRetry: controller.load,
///   onCopy: copyToClipboard,
/// );
/// ```
class ConnectDevicePanel extends StatelessWidget {
  /// Creates the panel for [info].
  const ConnectDevicePanel({
    required this.info,
    required this.onCopy,
    this.isLoading = false,
    this.error,
    this.onRetry,
    this.copyUnavailableReason,
    super.key,
  });

  /// What to show, or null while it has not been read.
  final ConnectDeviceInfo? info;

  /// Whether [info] is being read. Shows a loader instead of the panel.
  final bool isLoading;

  /// Why [info] could not be read, in the caller's words, or null. Shown
  /// with a Retry button in place of the panel.
  final String? error;

  /// Reads [info] again after [error].
  final VoidCallback? onRetry;

  /// Copies the address, the link or the household note, however the app
  /// copies things.
  final Future<void> Function(String text) onCopy;

  /// Why copying is impossible right now, which disables every copy button.
  final String? copyUnavailableReason;

  /// The note **Copy a note for your household** copies: the address and
  /// the ID, and what to do if a device shows another ID.
  static String householdNote(ConnectDeviceInfo info) =>
      'Our Quark is at ${info.address} — open that on any phone or computer '
      'at home. Its ID is ${info.fingerprint}. If a device ever shows a '
      'different ID for our Quark, don’t sign in there.';

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final caption = TextStyle(color: tokens.secondaryForeground, fontSize: 13);
    final info = this.info;
    final error = this.error;

    final List<Widget> children;
    if (isLoading || (info == null && error == null)) {
      children = [const Center(child: QuarkLoader())];
    } else if (info == null) {
      children = [
        Text(error!, style: TextStyle(color: tokens.error)),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton.icon(
            key: const ValueKey('connect_device_retry'),
            onPressed: onRetry,
            icon: const Icon(QuarkIcons.refresh, size: 16),
            label: const Text('Retry'),
          ),
        ),
      ];
    } else {
      children = [
        QuarkDetailRow(
          key: const ValueKey('connect_device_address'),
          label: 'Your Quark is at',
          value: info.address,
          selectable: true,
          actions: [
            CopyButton(
              key: const ValueKey('connect_device_address_copy'),
              text: info.address,
              onCopy: onCopy,
              unavailableReason: copyUnavailableReason,
            ),
          ],
        ),
        Text(
          'To open your Quark on a phone, scan this code with its camera. On '
          'a computer, copy the link below. Either way there’s no address '
          'to type.',
          style: caption,
        ),
        Center(
          child: QuarkQrCode(
            key: const ValueKey('connect_device_qr'),
            data: info.pairingLink,
            semanticLabel: 'Code to scan with a phone’s camera',
          ),
        ),
        QuarkDetailRow(
          key: const ValueKey('connect_device_link'),
          label: 'Link',
          value: info.pairingLink,
          selectable: true,
          actions: [
            CopyButton(
              key: const ValueKey('connect_device_link_copy'),
              text: info.pairingLink,
              onCopy: onCopy,
              unavailableReason: copyUnavailableReason,
            ),
          ],
        ),
        QuarkDetailRow(
          key: const ValueKey('connect_device_id'),
          label: 'Quark ID',
          value: info.fingerprint,
          selectable: true,
        ),
        Text(
          'Your Quark always has this ID. If a device ever shows a different '
          'ID for your Quark, don’t sign in there — it may not be your Quark.',
          style: caption,
        ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: CopyButton(
            key: const ValueKey('connect_device_note_copy'),
            text: householdNote(info),
            onCopy: onCopy,
            unavailableReason: copyUnavailableReason,
            variant: CopyButtonVariant.outlined,
            label: 'Copy a note for your household',
          ),
        ),
      ];
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacingSm,
      children: children,
    );
  }
}
