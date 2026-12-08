import 'package:material_ui/material_ui.dart';

import '../../core/copy_button.dart';
import '../../core/quark_detail_row.dart';
import '../../theme/quark_tokens.dart';

/// The Quark's support ID on the remote access panel (#4543): its household,
/// with a copy button, and its node name in smaller text below. A user reads
/// these to support so it can find the Quark's registration.
///
/// Key prefixes: `remote_access_support_id` on the row and
/// `remote_access_support_id_copy` on its copy button.
///
/// ```dart
/// RemoteAccessSupportId(
///   household: 'household-0123456789abcdef',
///   nodeName: 'quark-abcd1234',
///   onCopy: copy,
/// );
/// ```
class RemoteAccessSupportId extends StatelessWidget {
  /// Creates the row for [household].
  const RemoteAccessSupportId({
    required this.household,
    required this.onCopy,
    this.nodeName,
    this.copyUnavailableReason,
    super.key,
  });

  /// The Headscale household the Quark enrolled into.
  final String household;

  /// The Quark's node on the tailnet, or null when it is not known.
  final String? nodeName;

  /// Copies the household, however the app copies things.
  final Future<void> Function(String text) onCopy;

  /// Why copying is impossible right now, which disables the copy button.
  final String? copyUnavailableReason;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final nodeName = this.nodeName;
    return Column(
      key: const ValueKey('remote_access_support_id'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        QuarkDetailRow(
          label: 'Support ID',
          value: household,
          selectable: true,
          actions: [
            CopyButton(
              key: const ValueKey('remote_access_support_id_copy'),
              text: household,
              onCopy: onCopy,
              unavailableReason: copyUnavailableReason,
            ),
          ],
        ),
        if (nodeName != null)
          Text(
            nodeName,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: tokens.secondaryForeground),
          ),
      ],
    );
  }
}
