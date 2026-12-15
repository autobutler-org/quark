import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/file_tree_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Indented inline status row shown inside an expanded folder when it is empty
/// or failed to load (#3242).
class FileTreeStatusRow extends StatelessWidget {
  /// Creates a status row for an empty or failed folder entry.
  const FileTreeStatusRow({
    required this.entry,
    required this.onRetry,
    super.key,
  });

  /// The non-node entry (`FileTreeEmptyEntry` or `FileTreeErrorEntry`) to show.
  final FileTreeEntry entry;

  /// Retries loading the folder at the given path when an error row is tapped.
  final ValueChanged<String> onRetry;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    final indent = tokens.spacingSm + math.min(entry.depth, 8) * 16.0 + 24.0;

    return switch (entry) {
      FileTreeEmptyEntry() => ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 36),
        child: Padding(
          padding: EdgeInsets.only(left: indent, right: tokens.spacingMd),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              'Empty folder',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textTheme.bodySmall?.copyWith(
                color: tokens.mutedForeground,
              ),
            ),
          ),
        ),
      ),
      FileTreeErrorEntry(:final parentPath, :final error) => ConstrainedBox(
        constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
        child: Padding(
          padding: EdgeInsets.only(left: indent, right: tokens.spacingSm),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  Errors.message(error, 'load this folder'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.bodySmall?.copyWith(color: tokens.error),
                ),
              ),
              TextButton(
                style: TextButton.styleFrom(
                  minimumSize: const Size(
                    kMinInteractiveDimension,
                    kMinInteractiveDimension,
                  ),
                ),
                onPressed: () => onRetry(parentPath),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      ),
      FileTreeNodeEntry() => const SizedBox.shrink(),
    };
  }
}
