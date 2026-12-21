import 'package:material_ui/material_ui.dart';

import '../../core/copy_button.dart';
import '../../settings/settings_row.dart';
import '../../theme/quark_tokens.dart';

/// The part of a [ShareSheet] that publishes a folder as a website: a heading,
/// a switch whose line says who can then open the folder, and the site's
/// address with a copy button while it is on.
///
/// A part of [ShareSheet], tested through it.
///
/// Keys: `share_publish` on the switch and `share_site_url` on the address,
/// plus [CopyButton]'s `copy_button`.
class PublishSection extends StatelessWidget {
  /// Creates the section.
  const PublishSection({
    required this.siteUrl,
    required this.onSetPublished,
    required this.onCopySite,
    this.isPublishing = false,
    this.copyUnavailableReason,
    super.key,
  });

  /// The site's address, or null while the folder is not published.
  final String? siteUrl;

  /// Called with whether to publish when the switch is flipped.
  final ValueChanged<bool> onSetPublished;

  /// Copies the site's address.
  final Future<void> Function(String url) onCopySite;

  /// Whether a change is in flight, which disables the switch.
  final bool isPublishing;

  /// Why copying is impossible right now, written by the app; null when it
  /// works.
  final String? copyUnavailableReason;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final siteUrl = this.siteUrl;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Website',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        SettingsRow.toggle(
          key: const ValueKey('share_publish'),
          title: const Text('Publish as a website'),
          subtitle: const Text(
            'Anyone who can reach this Quark can open everything in this '
            'folder, without signing in.',
          ),
          value: siteUrl != null,
          onChanged: isPublishing ? null : onSetPublished,
        ),
        if (siteUrl != null)
          Row(
            children: [
              Expanded(
                child: SelectableText(
                  siteUrl,
                  key: const ValueKey('share_site_url'),
                  style: TextStyle(color: tokens.mutedForeground),
                ),
              ),
              CopyButton(
                text: siteUrl,
                onCopy: onCopySite,
                unavailableReason: copyUnavailableReason,
              ),
            ],
          ),
      ],
    );
  }
}
