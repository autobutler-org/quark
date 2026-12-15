import 'package:material_ui/material_ui.dart';
import 'package:quark/models/feed.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Displays one OPML outline entry with its preview or import status, optional
/// folder label, canonical or source URL, and failure/skip reason (#3718).
class FeedOpmlItemRow extends StatelessWidget {
  /// Creates a row rendering [item].
  const FeedOpmlItemRow({
    required this.item,
    this.showFolder = false,
    super.key,
  });

  /// Outline preview or import outcome to render.
  final OpmlImportItem item;

  /// Whether to show an inline folder chip when [item.folder] is non-empty.
  final bool showFolder;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final (:icon, :color, :label) = switch (item.status) {
      OpmlImportItemStatus.add => (
        icon: QuarkIcons.check_circle_outline,
        color: tokens.primary,
        label: 'Will add',
      ),
      OpmlImportItemStatus.added => (
        icon: QuarkIcons.check_circle_outline,
        color: tokens.primary,
        label: 'Added',
      ),
      OpmlImportItemStatus.duplicate => (
        icon: QuarkIcons.info_outline,
        color: tokens.secondaryForeground,
        label: 'Duplicate',
      ),
      OpmlImportItemStatus.failed => (
        icon: QuarkIcons.error_outline,
        color: tokens.error,
        label: 'Failed',
      ),
    };

    return Container(
      margin: EdgeInsets.only(bottom: tokens.spacingXs),
      padding: EdgeInsets.all(tokens.spacingSm),
      decoration: BoxDecoration(
        color: tokens.card,
        borderRadius: BorderRadius.circular(tokens.radiusSm),
        border: Border.all(
          color: item.status == OpmlImportItemStatus.failed
              ? tokens.error.withValues(alpha: 0.4)
              : tokens.border,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: tokens.spacingSm,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(icon, size: 18, color: color),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              spacing: 2,
              children: [
                Wrap(
                  spacing: tokens.spacingXs,
                  runSpacing: tokens.spacingXs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      item.displayTitle,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: tokens.foreground,
                      ),
                    ),
                    QuarkTintBadge(label: label, color: color, dense: true),
                    if (showFolder && item.folder.isNotEmpty)
                      QuarkTintBadge(
                        label: item.folder,
                        color: tokens.secondaryForeground,
                        dense: true,
                      ),
                  ],
                ),
                if (item.url.isNotEmpty)
                  Text(
                    item.url,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: tokens.secondaryForeground,
                    ),
                  ),
                if (item.reason.isNotEmpty)
                  Text(
                    item.reason,
                    style: TextStyle(
                      fontSize: 12,
                      color: item.status == OpmlImportItemStatus.failed
                          ? tokens.error
                          : tokens.secondaryForeground,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
