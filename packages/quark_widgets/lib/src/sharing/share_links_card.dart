import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../layout/refresh_icon_button.dart';
import '../models/share_link_expiry.dart';
import '../models/share_link_item.dart';
import '../theme/quark_tokens.dart';
import 'share_links_card/share_link_row.dart';

/// A settings card listing expiring public share links so the user can see
/// when each link expires, copy it, extend its expiry, or remove it (#1338).
///
/// Data in, callbacks out: [links], [isLoading], [error], and [busyIds] come
/// from the caller; [onCopy], [onExtend], and [onRevoke] report actions back.
///
/// Key prefixes, where `<id>` is [ShareLinkItem.id]:
/// `share_link_row_<id>`, `share_link_status_<id>`, `share_link_extend_<id>`,
/// `share_link_extend_<id>_<expiry>`, `share_link_revoke_<id>`, and
/// `refresh_button` when [onRefresh] is provided.
///
/// ```dart
/// ShareLinksCard(
///   links: items,
///   onCopy: (url) => copyToClipboard(context, url),
///   onExtend: (id, expiry) => controller.extend(id, expiry),
///   onRevoke: (id) => confirmAndRevoke(id),
/// );
/// ```
class ShareLinksCard extends StatelessWidget {
  /// Creates a share links management card.
  const ShareLinksCard({
    required this.links,
    required this.onCopy,
    required this.onExtend,
    required this.onRevoke,
    this.isLoading = false,
    this.error,
    this.busyIds = const {},
    this.onRefresh,
    this.copyUnavailableReason,
    super.key,
  });

  /// Share links to show, newest first.
  final List<ShareLinkItem> links;

  /// Copies a link URL to the clipboard.
  final Future<void> Function(String url) onCopy;

  /// Extends or updates the expiry of the link with `id`.
  final void Function(int id, ShareLinkExpiry expiry) onExtend;

  /// Removes the link with `id`.
  final ValueChanged<int> onRevoke;

  /// Whether the list is currently loading.
  final bool isLoading;

  /// Plain-language error message composed by the app, or null.
  final String? error;

  /// IDs of links that have an extend or remove request in flight.
  final Set<int> busyIds;

  /// Optional refresh callback shown in the card header.
  final VoidCallback? onRefresh;

  /// Why copying is unavailable right now, or null when copying works.
  final String? copyUnavailableReason;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final onRefresh = this.onRefresh;

    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            contentPadding: EdgeInsets.symmetric(horizontal: tokens.spacingMd),
            minTileHeight: kMinInteractiveDimension,
            minVerticalPadding: tokens.spacingSm,
            title: Text(
              'Share links',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            subtitle: Text(
              'Links anyone can open without signing in',
              style: theme.textTheme.bodySmall?.copyWith(
                color: tokens.mutedForeground,
              ),
            ),
            trailing: onRefresh == null
                ? null
                : RefreshIconButton(
                    isRefreshing: isLoading,
                    onPressed: onRefresh,
                    tooltip: 'Refresh share links',
                  ),
          ),
          if (isLoading && links.isEmpty)
            Padding(
              padding: EdgeInsets.all(tokens.spacingMd),
              child: const Center(child: QuarkLoader(size: 20)),
            ),
          if (error != null)
            ListTile(
              contentPadding: EdgeInsets.symmetric(
                horizontal: tokens.spacingMd,
              ),
              minTileHeight: kMinInteractiveDimension,
              minVerticalPadding: tokens.spacingSm,
              horizontalTitleGap: tokens.spacingSm,
              leading: Icon(
                QuarkIcons.error_outline,
                color: theme.colorScheme.error,
              ),
              title: Text(error, style: theme.textTheme.bodyMedium),
            ),
          if (links.isEmpty && !isLoading && error == null)
            ListTile(
              contentPadding: EdgeInsets.symmetric(
                horizontal: tokens.spacingMd,
              ),
              minTileHeight: kMinInteractiveDimension,
              minVerticalPadding: tokens.spacingSm,
              title: Text(
                'No share links yet. Open Share on any file or folder to create one.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: tokens.mutedForeground,
                ),
              ),
            ),
          for (final link in links) ...[
            const Divider(height: 1),
            ShareLinkRow(
              link: link,
              isBusy: busyIds.contains(link.id),
              onCopy: onCopy,
              onExtend: (expiry) => onExtend(link.id, expiry),
              onRevoke: () => onRevoke(link.id),
              copyUnavailableReason: copyUnavailableReason,
            ),
          ],
        ],
      ),
    );
  }
}
