import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/copy_button.dart';
import '../../core/quark_loader.dart';
import '../../models/guest_upload_link_item.dart';
import '../../models/share_link_expiry.dart';
import '../../theme/quark_tokens.dart';

/// One album guest upload link row showing its URL, expiry state, destination
/// folder, upload count and contributor summary, copy button, extend/renew
/// menu, and remove button (#4183).
///
/// A part of `GuestUploadSheet`, tested through it. Layouts wrap actions
/// cleanly so narrow viewports never overflow.
///
/// Key prefixes, where `<id>` is [GuestUploadLinkItem.id]:
/// `guest_upload_row_<id>`, `guest_upload_status_<id>`,
/// `guest_upload_folder_<id>`, `guest_upload_summary_<id>`,
/// `guest_upload_extend_<id>`, `guest_upload_extend_<id>_<expiry>`, and
/// `guest_upload_revoke_<id>`.
class GuestUploadLinkRow extends StatelessWidget {
  /// Creates a row for [link].
  const GuestUploadLinkRow({
    required this.link,
    required this.onCopy,
    required this.onExtend,
    required this.onRevoke,
    this.isBusy = false,
    this.copyUnavailableReason,
    super.key,
  });

  /// The guest upload link to display.
  final GuestUploadLinkItem link;

  /// Copies [GuestUploadLinkItem.url] to the clipboard.
  final Future<void> Function(String url) onCopy;

  /// Extends or renews the link's expiry. Null disables the extend menu.
  final ValueChanged<ShareLinkExpiry>? onExtend;

  /// Revokes and removes the link. Null disables the remove button.
  final VoidCallback? onRevoke;

  /// Whether an extend or remove request for this link is currently in flight.
  final bool isBusy;

  /// Why copying is unavailable right now, or null when copying works.
  final String? copyUnavailableReason;

  String _uploadSummary() {
    final added = link.uploadedCount == 1
        ? '1 photo added'
        : '${link.uploadedCount} photos added';
    final countPart = link.maxUploads > 0
        ? '$added (${link.uploadedCount} of ${link.maxUploads} limit)'
        : added;
    if (link.contributors.isEmpty) return countPart;
    final people = [
      for (final c in link.contributors) '${c.displayName} (${c.photoCount})',
    ].join(', ');
    return '$countPart · $people';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);

    return Padding(
      key: ValueKey('guest_upload_row_${link.id}'),
      padding: EdgeInsets.symmetric(vertical: tokens.spacingSm),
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
                    Text(
                      link.url,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: tokens.mutedForeground,
                      ),
                    ),
                    SizedBox(height: tokens.spacingXs / 2),
                    Text(
                      link.expiryText,
                      key: ValueKey('guest_upload_status_${link.id}'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: link.isExpired
                            ? tokens.error
                            : tokens.mutedForeground,
                        fontWeight: link.isExpired
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                    if (link.folderPath.isNotEmpty)
                      Text(
                        'Saves to ${link.folderPath}',
                        key: ValueKey('guest_upload_folder_${link.id}'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: tokens.mutedForeground,
                        ),
                      ),
                    Text(
                      _uploadSummary(),
                      key: ValueKey('guest_upload_summary_${link.id}'),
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
                  key: ValueKey('guest_upload_extend_${link.id}'),
                  enabled: onExtend != null,
                  tooltip: link.isExpired
                      ? 'Reactivate and set a new expiry'
                      : 'Extend or change expiry',
                  onSelected: onExtend,
                  itemBuilder: (context) => [
                    for (final expiry in ShareLinkExpiry.values)
                      PopupMenuItem(
                        key: ValueKey(
                          'guest_upload_extend_${link.id}_${expiry.name}',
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
                  key: ValueKey('guest_upload_revoke_${link.id}'),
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
