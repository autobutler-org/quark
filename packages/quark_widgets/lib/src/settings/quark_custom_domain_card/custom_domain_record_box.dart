import 'package:material_ui/material_ui.dart';

import '../../core/copy_button.dart';
import '../../core/quark_detail_row.dart';
import '../../theme/quark_tokens.dart';

/// Copyable CNAME record instructions inside [QuarkCustomDomainCard] (#1558):
/// `Type: CNAME`, `Name: <domain>`, and `Target: <cnameTarget>`.
///
/// Keys: `custom_domain_record_box`, `custom_domain_record_type`,
/// `custom_domain_record_name`, `custom_domain_record_target`,
/// `custom_domain_copy_name`, and `custom_domain_copy_target`.
class CustomDomainRecordBox extends StatelessWidget {
  /// Creates the CNAME record instruction box.
  const CustomDomainRecordBox({
    required this.domain,
    required this.cnameTarget,
    this.onCopy,
    this.copyUnavailableReason,
    super.key,
  });

  /// The configured custom subdomain.
  final String domain;

  /// The Quark's MagicDNS hostname the CNAME should point to.
  final String cnameTarget;

  /// Copies a field value to the clipboard. Null hides copy buttons.
  final Future<void> Function(String text)? onCopy;

  /// Why copying is unavailable right now, which disables copy buttons.
  final String? copyUnavailableReason;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final onCopy = this.onCopy;

    return DecoratedBox(
      key: const ValueKey('custom_domain_record_box'),
      decoration: BoxDecoration(
        color: tokens.input,
        border: Border.all(color: tokens.border),
        borderRadius: BorderRadius.circular(tokens.radiusMd),
      ),
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Add this CNAME record at your DNS provider',
              style: theme.textTheme.bodySmall?.copyWith(
                color: tokens.secondaryForeground,
                fontWeight: FontWeight.w600,
              ),
            ),
            SizedBox(height: tokens.spacingXs),
            const QuarkDetailRow(
              key: ValueKey('custom_domain_record_type'),
              label: 'Type',
              value: 'CNAME',
            ),
            QuarkDetailRow(
              key: const ValueKey('custom_domain_record_name'),
              label: 'Name',
              value: domain,
              selectable: true,
              actions: [
                if (onCopy != null)
                  CopyButton(
                    key: const ValueKey('custom_domain_copy_name'),
                    text: domain,
                    onCopy: onCopy,
                    unavailableReason: copyUnavailableReason,
                  ),
              ],
            ),
            QuarkDetailRow(
              key: const ValueKey('custom_domain_record_target'),
              label: 'Target',
              value: cnameTarget,
              selectable: true,
              actions: [
                if (onCopy != null)
                  CopyButton(
                    key: const ValueKey('custom_domain_copy_target'),
                    text: cnameTarget,
                    onCopy: onCopy,
                    unavailableReason: copyUnavailableReason,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
