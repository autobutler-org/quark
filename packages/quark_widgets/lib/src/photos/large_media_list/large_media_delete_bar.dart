import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/format_bytes.dart';
import '../../core/quark_loader.dart';
import '../../theme/quark_tokens.dart';

/// The bar under a `LargeMediaList` while items are marked: how many and how
/// big they are together, a Clear button, and the delete button.
///
/// Key prefixes: `large_media_selection_summary` on the count,
/// `large_media_clear_selection` on Clear, and `large_media_delete` on the
/// delete button.
///
/// ```dart
/// LargeMediaDeleteBar(
///   count: 2,
///   bytes: 3 << 30,
///   onDelete: confirmAndDelete,
///   onClear: controller.clearSelection,
/// );
/// ```
class LargeMediaDeleteBar extends StatelessWidget {
  /// Creates the bar for [count] items totaling [bytes].
  const LargeMediaDeleteBar({
    required this.count,
    required this.bytes,
    required this.onDelete,
    this.onClear,
    this.isDeleting = false,
    super.key,
  });

  /// How many items are marked.
  final int count;

  /// Their sizes added up.
  final int bytes;

  /// Called when the delete button is tapped.
  final VoidCallback onDelete;

  /// Called when Clear is tapped. Null hides it.
  final VoidCallback? onClear;

  /// Whether a delete is running, which busies the delete button and
  /// disables Clear.
  final bool isDeleting;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final onClear = this.onClear;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.background,
        border: Border(top: BorderSide(color: tokens.border)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.all(tokens.spacingMd),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '$count ${count == 1 ? 'item' : 'items'} · '
                      '${formatBytes(bytes)}',
                      key: const ValueKey('large_media_selection_summary'),
                      style: TextStyle(
                        fontSize: 13,
                        color: tokens.mutedForeground,
                      ),
                    ),
                  ),
                  if (onClear != null)
                    TextButton(
                      key: const ValueKey('large_media_clear_selection'),
                      onPressed: isDeleting ? null : onClear,
                      child: const Text('Clear'),
                    ),
                ],
              ),
              SizedBox(height: tokens.spacingSm),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  key: const ValueKey('large_media_delete'),
                  style: FilledButton.styleFrom(
                    backgroundColor: tokens.error,
                    foregroundColor: tokens.errorForeground,
                  ),
                  onPressed: isDeleting ? null : onDelete,
                  icon: isDeleting
                      ? const QuarkLoader(size: 20)
                      : const Icon(QuarkIcons.delete_outline),
                  label: Text('Delete $count ${count == 1 ? 'item' : 'items'}'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
