import 'package:material_ui/material_ui.dart';

import '../core/copy_button.dart';
import '../core/quark_detail_row.dart';

/// What a saved Quark looked like when it last answered, for a user to read
/// to support (#4543): its name, address, remote address, household and node
/// name. The caller passes what the device cached, so it works with no
/// connection. A field that is null is left out.
///
/// Copy all hands every shown field, one `Label: value` per line, to
/// [onCopy].
///
/// Key prefixes: `support_info_<field>` on each row (`name`, `address`,
/// `remote_address`, `household`, `node_name`), `support_info_copy_all` and
/// `support_info_close`.
///
/// ```dart
/// SupportInfoDialog(
///   name: host.name,
///   address: host.hostAddress,
///   remoteAddress: host.remoteAddress,
///   household: host.household,
///   nodeName: host.nodeName,
///   onCopy: copy,
///   onClose: () => Navigator.of(context).pop(),
/// );
/// ```
class SupportInfoDialog extends StatelessWidget {
  /// Creates the dialog for the Quark called [name] at [address].
  const SupportInfoDialog({
    required this.name,
    required this.address,
    required this.onCopy,
    required this.onClose,
    this.remoteAddress,
    this.household,
    this.nodeName,
    this.copyUnavailableReason,
    super.key,
  });

  /// The Quark's name on this device.
  final String name;

  /// The address the Quark answers on at home.
  final String address;

  /// Where the Quark answers through remote access, or null.
  final String? remoteAddress;

  /// The Headscale household the Quark enrolled into, or null.
  final String? household;

  /// The Quark's node on the tailnet, or null.
  final String? nodeName;

  /// Copies the text, however the app copies things.
  final Future<void> Function(String text) onCopy;

  /// Why copying is impossible right now, which disables Copy all.
  final String? copyUnavailableReason;

  /// Closes the dialog.
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final fields = [
      ('name', 'Name', name),
      ('address', 'Address', address),
      ('remote_address', 'Remote address', remoteAddress),
      ('household', 'Household', household),
      ('node_name', 'Node name', nodeName),
    ];
    final shown = [
      for (final (id, label, value) in fields)
        if (value != null && value.isNotEmpty) (id, label, value),
    ];
    return AlertDialog(
      scrollable: true,
      title: const Text('Support info'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (id, label, value) in shown)
            QuarkDetailRow(
              key: ValueKey('support_info_$id'),
              label: label,
              value: value,
              selectable: true,
            ),
        ],
      ),
      actions: [
        TextButton(
          key: const ValueKey('support_info_close'),
          onPressed: onClose,
          child: const Text('Close'),
        ),
        CopyButton(
          key: const ValueKey('support_info_copy_all'),
          text: [
            for (final (_, label, value) in shown) '$label: $value',
          ].join('\n'),
          onCopy: onCopy,
          label: 'Copy all',
          variant: CopyButtonVariant.outlined,
          unavailableReason: copyUnavailableReason,
        ),
      ],
    );
  }
}
