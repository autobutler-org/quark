import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// Displays one labeled version value (such as the current version or a ready
/// update) with an optional release-notes button inside
/// `QuarkUpdatesStatusCard`.
class QuarkUpdateVersionRow extends StatelessWidget {
  /// Creates a version block for [label] showing [version].
  const QuarkUpdateVersionRow({
    required this.label,
    required this.version,
    required this.versionKey,
    this.caption,
    this.releaseNotesLabel,
    this.releaseNotesKey,
    this.onOpenReleaseNotes,
    super.key,
  });

  /// Short heading above the version, such as `"Current version"`.
  final String label;

  /// Formatted version text, such as `"v0.42.0"`.
  final String version;

  /// Deterministic key applied to the version text widget.
  final Key versionKey;

  /// Optional short note beneath the version, such as `"Ready to install"`.
  final String? caption;

  /// Optional label for the release notes button.
  final String? releaseNotesLabel;

  /// Optional key for the release notes button.
  final Key? releaseNotesKey;

  /// Called when the release notes button is tapped. Null hides the button.
  final VoidCallback? onOpenReleaseNotes;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final linkInset = tokens.spacingSm;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: theme.textTheme.bodySmall?.copyWith(
            color: tokens.secondaryForeground,
            fontWeight: FontWeight.w600,
          ),
        ),
        SizedBox(height: tokens.spacingXs),
        Text(
          version,
          key: versionKey,
          style: theme.textTheme.headlineSmall?.copyWith(
            color: tokens.cardForeground,
            fontWeight: FontWeight.bold,
          ),
        ),
        if (caption != null) ...[
          SizedBox(height: tokens.spacingXs),
          Text(
            caption!,
            style: theme.textTheme.bodySmall?.copyWith(
              color: tokens.secondaryForeground,
            ),
          ),
        ],
        if (onOpenReleaseNotes != null)
          Transform.translate(
            offset: Offset(
              Directionality.of(context) == TextDirection.rtl
                  ? linkInset
                  : -linkInset,
              0,
            ),
            child: TextButton.icon(
              key: releaseNotesKey,
              onPressed: onOpenReleaseNotes,
              icon: const Icon(QuarkIcons.open_in_new, size: 16),
              label: Text(releaseNotesLabel ?? "What's in this release"),
              style: TextButton.styleFrom(
                padding: EdgeInsets.symmetric(horizontal: linkInset),
              ),
            ),
          ),
      ],
    );
  }
}
