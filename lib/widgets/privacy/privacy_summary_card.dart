import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One point of the plain-language summary at the top of the Privacy Policy.
typedef PrivacySummaryPoint = ({IconData icon, String headline, String body});

/// The core privacy guarantees shown at the top of the Privacy Policy page.
const List<PrivacySummaryPoint> kPrivacySummaryPoints = [
  (
    icon: QuarkIcons.home,
    headline: 'Your data stays on your Quark',
    body:
        'Photos, files, calendars, chat history, and vault entries live on '
        'your household Quark device. AutoButler does not host or store your '
        'files in the cloud.',
  ),
  (
    icon: QuarkIcons.shield_outlined,
    headline: 'Zero telemetry, analytics, or tracking',
    body:
        'Quark ships with no analytics SDKs, no ad networks, no cross-app '
        'tracking, and no automatic crash uploads.',
  ),
  (
    icon: QuarkIcons.lock_outline,
    headline: 'Permissions and external calls are explicit',
    body:
        'Mobile permissions are requested only for features you use, and '
        'optional external services run only when enabled or requested.',
  ),
];

/// Plain-language summary card shown at the top of `PrivacyPage`.
///
/// Key: `privacy_summary`.
class PrivacySummaryCard extends StatelessWidget {
  /// Creates the summary card.
  const PrivacySummaryCard({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);

    return Container(
      key: const ValueKey('privacy_summary'),
      padding: EdgeInsets.all(tokens.spacingMd),
      decoration: BoxDecoration(
        color: tokens.card,
        borderRadius: BorderRadius.circular(tokens.radiusLg),
        border: Border.all(color: tokens.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'At a glance',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
              color: tokens.cardForeground,
            ),
          ),
          SizedBox(height: tokens.spacingSm + tokens.spacingXs),
          for (final point in kPrivacySummaryPoints) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(point.icon, size: 18, color: tokens.primary),
                SizedBox(width: tokens.spacingSm + 2),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        point.headline,
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: tokens.cardForeground,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        point.body,
                        style: theme.textTheme.bodySmall?.copyWith(
                          height: 1.45,
                          color: tokens.secondaryForeground,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (point != kPrivacySummaryPoints.last)
              SizedBox(height: tokens.spacingSm + tokens.spacingXs),
          ],
        ],
      ),
    );
  }
}
