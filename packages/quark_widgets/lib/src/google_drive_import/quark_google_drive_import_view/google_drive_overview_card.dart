import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../layout/quark_section.dart';
import '../../theme/quark_tokens.dart';

/// Explains what the Google Drive import copies, its one-time snapshot nature,
/// Workspace conversion limits, credential revocation, and the Takeout boundary
/// for Google Photos camera rolls.
class GoogleDriveOverviewCard extends StatelessWidget {
  /// Creates the overview card.
  const GoogleDriveOverviewCard({super.key});

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    final bodyStyle = textTheme.bodyMedium?.copyWith(color: tokens.foreground);
    final mutedStyle = textTheme.bodySmall?.copyWith(
      color: tokens.secondaryForeground,
    );

    const facts = [
      (
        QuarkIcons.cloud_done_outlined,
        'One-time snapshot, not sync',
        'Copies My Drive directly from Google onto your Quark into a dated '
            'folder. Nothing is written back to Google Drive.',
      ),
      (
        QuarkIcons.check_circle_outline,
        'Access is revoked automatically',
        'Your Google credential stays only on this Quark outside backups and '
            'is revoked at Google and deleted when the import finishes or is '
            'canceled.',
      ),
      (
        QuarkIcons.description_outlined,
        'Workspace conversion limits',
        'Google Docs, Sheets, Slides, Drawings, and Vids export as .docx, '
            '.xlsx, .pptx, .svg, and .mp4. Comments, suggestions, version '
            'history, Apps Script, and IMPORTRANGE formulas do not carry over.',
      ),
      (
        QuarkIcons.info_outline,
        'Google Photos camera roll stays on Takeout',
        'Images and videos saved as Drive files are copied, while your Google '
            'Photos camera roll and accounts enrolled in Google Advanced '
            'Protection use Google Takeout import.',
      ),
    ];

    return QuarkSection(
      key: const ValueKey('gdrive_overview_section'),
      title: 'How Google Drive import works',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < facts.length; i++) ...[
            if (i > 0) SizedBox(height: tokens.spacingSm),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: EdgeInsets.only(top: tokens.spacingXs / 2),
                  child: Icon(
                    facts[i].$1,
                    size: 18,
                    color: tokens.secondaryForeground,
                  ),
                ),
                SizedBox(width: tokens.spacingSm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        facts[i].$2,
                        style: bodyStyle?.copyWith(fontWeight: FontWeight.w600),
                      ),
                      SizedBox(height: tokens.spacingXs / 2),
                      Text(facts[i].$3, style: mutedStyle),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
