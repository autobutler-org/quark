import 'package:material_ui/material_ui.dart';

import '../../core/quark_loader.dart';
import '../../theme/quark_tokens.dart';

/// The strip above a `FileVersionsPanel`'s rows while the user is picking two
/// saved versions to compare: a plain instruction that updates as versions are
/// picked, a Cancel button, and a Compare button that turns on once two are
/// chosen.
///
/// Key prefixes: `version_compare_bar` on the strip,
/// `file_versions_compare_cancel` on Cancel and
/// `file_versions_compare_confirm` on Compare.
class VersionCompareBar extends StatelessWidget {
  /// Creates the bar for [selectedCount] chosen versions.
  const VersionCompareBar({
    required this.selectedCount,
    this.isBusy = false,
    this.onCompare,
    this.onCancel,
    super.key,
  });

  /// How many versions are picked right now: 0, 1 or 2.
  final int selectedCount;

  /// Whether the comparison is loading; shows a loader on Compare and dims
  /// Cancel.
  final bool isBusy;

  /// Called when Compare is tapped with two versions picked. Null dims it.
  final VoidCallback? onCompare;

  /// Called when Cancel is tapped. Null dims it.
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final prompt = switch (selectedCount) {
      0 => 'Choose two versions to compare.',
      1 => 'Choose one more version to compare.',
      _ => 'Ready to compare. The earlier version is shown first.',
    };
    final ready = selectedCount == 2 && !isBusy;

    return Container(
      key: const ValueKey('version_compare_bar'),
      padding: EdgeInsets.all(tokens.spacingSm),
      decoration: BoxDecoration(
        color: tokens.sidebar,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        border: Border.all(color: tokens.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            liveRegion: true,
            child: Text(prompt, style: theme.textTheme.bodyMedium),
          ),
          SizedBox(height: tokens.spacingSm),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: tokens.spacingSm,
            runSpacing: tokens.spacingSm,
            children: [
              TextButton(
                key: const ValueKey('file_versions_compare_cancel'),
                onPressed: isBusy ? null : onCancel,
                child: const Text('Cancel'),
              ),
              FilledButton(
                key: const ValueKey('file_versions_compare_confirm'),
                onPressed: ready ? onCompare : null,
                child: isBusy
                    ? const QuarkLoader(size: 20)
                    : const Text('Compare'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
