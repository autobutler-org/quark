import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/copy_button.dart';
import '../../core/quark_loader.dart';
import '../../models/share_link_expiry.dart';
import '../../models/share_link_item.dart';
import '../../theme/quark_tokens.dart';

/// One expiring public share link row with its expiry status, password/usage
/// details, copy button, extend menu, and remove button (#1338).
///
/// Used by both `ShareLinksCard` (in Settings) and `ShareLinkSection` (inside
/// `ShareSheet`). Layouts wrap actions cleanly on narrow viewports so text
/// never overflows.
///
/// Key prefixes, where `<id>` is [ShareLinkItem.id]:
/// `share_link_row_<id>`, `share_link_status_<id>`, `share_link_extend_<id>`,
/// `share_link_extend_<id>_<expiry>`, and `share_link_revoke_<id>`.
class ShareLinkRow extends StatelessWidget {
  /// Creates a row for [link].
  const ShareLinkRow({
    required this.link,
    required this.onCopy,
    required this.onExtend,
    required this.onRevoke,
    this.showTargetName = true,
    this.isBusy = false,
    this.copyUnavailableReason,
    super.key,
  });

  /// The share link to display.
  final ShareLinkItem link;

  /// Copies [ShareLinkItem.url] to the clipboard.
  final Future<void> Function(String url) onCopy;

  /// Extends or updates the link's expiry. Null disables the extend menu.
  final ValueChanged<ShareLinkExpiry>? onExtend;

  /// Revokes and removes the link. Null disables the remove button.
  final VoidCallback? onRevoke;

  /// When true (the Settings list), shows the shared file or folder name and
  /// path. When false (inside `ShareSheet` for a single item), focuses on the
  /// link URL and status.
  final bool showTargetName;

  /// Whether a change to this link is currently in flight.
  final bool isBusy;

  /// Why copying is unavailable right now, or null when copying works.
  final String? copyUnavailableReason;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final detailParts = <String>[
      if (link.hasPassword) 'Password protected',
      if (link.accessCount == 1)
        'Opened 1 time'
      else if (link.accessCount > 1)
        'Opened ${link.accessCount} times',
      if (link.createdBy != null && link.createdBy!.isNotEmpty)
        'Created by ${link.createdBy}',
    ];

    return Padding(
      key: ValueKey('share_link_row_${link.id}'),
      padding: EdgeInsets.symmetric(
        horizontal: showTargetName ? tokens.spacingMd : 0,
        vertical: tokens.spacingSm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: EdgeInsets.only(top: tokens.spacingXs / 2),
                child: Icon(
                  link.isExpired ? QuarkIcons.link_off : QuarkIcons.link,
                  size: 20,
                  color: link.isExpired ? tokens.error : tokens.mutedForeground,
                ),
              ),
              SizedBox(width: tokens.spacingSm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (showTargetName) ...[
                      Text(
                        link.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (link.location != null &&
                          link.location!.isNotEmpty &&
                          link.location != link.name)
                        Text(
                          link.location!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: tokens.mutedForeground,
                          ),
                        ),
                    ] else
                      SelectableText(
                        link.url,
                        maxLines: 1,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: tokens.mutedForeground,
                        ),
                      ),
                    SizedBox(height: tokens.spacingXs / 2),
                    Text(
                      link.expiryText,
                      key: ValueKey('share_link_status_${link.id}'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: link.isExpired
                            ? tokens.error
                            : tokens.mutedForeground,
                        fontWeight: link.isExpired
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                    if (detailParts.isNotEmpty)
                      Text(
                        detailParts.join(' · '),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: tokens.mutedForeground,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          SizedBox(height: tokens.spacingXs),
          if (isBusy)
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: tokens.spacingXs),
                child: const QuarkLoader(size: 20),
              ),
            )
          else
            Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: tokens.spacingXs,
              runSpacing: tokens.spacingXs,
              children: [
                if (!link.isExpired)
                  CopyButton(
                    text: link.url,
                    onCopy: onCopy,
                    unavailableReason: copyUnavailableReason,
                  ),
                PopupMenuButton<ShareLinkExpiry>(
                  key: ValueKey('share_link_extend_${link.id}'),
                  enabled: onExtend != null,
                  tooltip: link.isExpired
                      ? 'Reactivate and set a new expiry'
                      : 'Extend or change expiry',
                  onSelected: onExtend,
                  itemBuilder: (context) => [
                    for (final expiry in ShareLinkExpiry.values)
                      PopupMenuItem(
                        key: ValueKey(
                          'share_link_extend_${link.id}_${expiry.name}',
                        ),
                        value: expiry,
                        child: Text(
                          expiry == ShareLinkExpiry.never
                              ? 'Never expire'
                              : 'Extend by ${expiry.label}',
                        ),
                      ),
                  ],
                  child: MouseRegion(
                    cursor: onExtend != null
                        ? SystemMouseCursors.click
                        : MouseCursor.defer,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: kMinInteractiveDimension,
                        minHeight: kMinInteractiveDimension,
                      ),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: tokens.spacingSm,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              QuarkIcons.schedule_rounded,
                              size: 18,
                              color: onExtend == null
                                  ? tokens.mutedForeground
                                  : theme.colorScheme.primary,
                            ),
                            SizedBox(width: tokens.spacingXs),
                            Text(
                              link.isExpired ? 'Renew' : 'Extend',
                              style: theme.textTheme.labelLarge?.copyWith(
                                color: onExtend == null
                                    ? tokens.mutedForeground
                                    : theme.colorScheme.primary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                TextButton.icon(
                  key: ValueKey('share_link_revoke_${link.id}'),
                  onPressed: onRevoke,
                  icon: const Icon(QuarkIcons.delete_outline, size: 18),
                  label: const Text('Remove'),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
