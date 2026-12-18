import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/cloud_import_file.dart';
import '../../theme/quark_tokens.dart';

/// One queued `.zip` archive row with its human-readable size and a 48dp
/// remove button inside `CloudImportUploadStep` (#904).
class CloudImportQueuedFileRow extends StatelessWidget {
  /// Creates a row for [file].
  const CloudImportQueuedFileRow({
    required this.file,
    required this.onRemove,
    super.key,
  });

  /// The queued archive metadata.
  final CloudImportFile file;

  /// Called when the user removes this archive from the queue.
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final sizeText = file.formattedSize;

    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacingMd,
          vertical: tokens.spacingXs,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Icon(
              QuarkIcons.archive_outlined,
              size: 20,
              color: tokens.secondaryForeground,
            ),
            SizedBox(width: tokens.spacingSm),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    file.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: tokens.cardForeground,
                    ),
                  ),
                  if (sizeText != null)
                    Text(
                      sizeText,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: tokens.mutedForeground,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                ],
              ),
            ),
            IconButton(
              key: ValueKey('cloud_import_remove_file_${file.id}'),
              tooltip: 'Remove ${file.name}',
              constraints: const BoxConstraints(
                minWidth: kMinInteractiveDimension,
                minHeight: kMinInteractiveDimension,
              ),
              onPressed: onRemove,
              icon: Icon(
                QuarkIcons.close,
                size: 20,
                color: tokens.secondaryForeground,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
