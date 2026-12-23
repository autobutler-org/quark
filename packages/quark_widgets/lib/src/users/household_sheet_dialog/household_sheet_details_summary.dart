import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// Compact summary inside [HouseholdSheetDialog] of the Quark details that
/// print automatically (#5224): name, home address, Quark ID, and admins.
class HouseholdSheetDetailsSummary extends StatelessWidget {
  /// Creates the summary card.
  const HouseholdSheetDetailsSummary({
    required this.quarkName,
    required this.homeAddress,
    required this.quarkId,
    required this.adminUsernames,
    super.key,
  });

  /// What this Quark is called.
  final String quarkName;

  /// Home network address printed with its `/connect?id=` QR code.
  final String homeAddress;

  /// Short Quark ID fingerprint.
  final String quarkId;

  /// Active admin usernames printed under "Who can look after it".
  final List<String> adminUsernames;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final labelStyle = Theme.of(context).textTheme.bodySmall?.copyWith(
      color: tokens.secondaryForeground,
      fontWeight: FontWeight.w600,
    );
    final valueStyle = Theme.of(
      context,
    ).textTheme.bodySmall?.copyWith(color: tokens.foreground);
    final rows = [
      ('Quark name', quarkName),
      ('Home address', homeAddress),
      ('Quark ID', quarkId),
      (
        'Who can look after it',
        adminUsernames.isEmpty ? 'None listed' : adminUsernames.join(', '),
      ),
    ];
    return Container(
      key: const ValueKey('household_sheet_details_summary'),
      padding: EdgeInsets.all(tokens.spacingSm),
      decoration: BoxDecoration(
        color: tokens.sidebar,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(color: tokens.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: tokens.spacingXs,
        children: [
          Text('Printed on the sheet', style: labelStyle),
          for (final (label, value) in rows)
            if (value.isNotEmpty)
              Text.rich(
                TextSpan(
                  children: [
                    TextSpan(text: '$label: ', style: labelStyle),
                    TextSpan(text: value, style: valueStyle),
                  ],
                ),
              ),
        ],
      ),
    );
  }
}
