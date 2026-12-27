import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/format_bytes.dart';
import '../core/quark_loader.dart';
import '../models/book_offline_state.dart';
import '../theme/quark_tokens.dart';

/// Shows whether a book is saved on this device, currently downloading with
/// determinate progress, or failed to save (#4920).
///
/// Renders nothing when [state] is [BookOfflineStatus.notSaved]. With
/// [compact] set to true (for book cover corners), renders a small circular
/// badge or progress ring; otherwise renders a plain-language pill such as
/// "Saved on this phone" or "Saving · 45%".
///
/// Key prefixes: `book_offline_badge` (or `<keyPrefix>_badge`) on the outer
/// badge and `book_offline_badge_progress` (or `<keyPrefix>_progress`) on the
/// determinate progress indicator.
///
/// ```dart
/// BookOfflineBadge(
///   state: const BookOfflineItemState(
///     status: BookOfflineStatus.saved,
///     bytes: 14800000,
///   ),
///   showSize: true,
/// );
/// ```
class BookOfflineBadge extends StatelessWidget {
  /// Creates an offline availability badge for [state].
  const BookOfflineBadge({
    required this.state,
    this.savedLabel = 'Saved on this phone',
    this.downloadingLabel = 'Saving',
    this.failedLabel = 'Save failed',
    this.compact = false,
    this.showSize = false,
    this.onTap,
    this.keyPrefix = 'book_offline',
    super.key,
  });

  /// Current offline availability state of the book.
  final BookOfflineItemState state;

  /// Plain-language label shown when the book is saved locally.
  final String savedLabel;

  /// Plain-language prefix shown while downloading.
  final String downloadingLabel;

  /// Plain-language label shown when the last save attempt failed.
  final String failedLabel;

  /// Whether to render a compact icon/ring variant suitable for cover corners.
  final bool compact;

  /// Whether to append the exact on-disk size (e.g. `· 14.2 MB`) when saved.
  final bool showSize;

  /// Optional tap handler (for example to cancel, retry, or inspect storage).
  final VoidCallback? onTap;

  /// Prefix for deterministic keys; defaults to `book_offline`.
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    if (state.status == BookOfflineStatus.notSaved) {
      return const SizedBox.shrink();
    }
    final tokens = QuarkTokens.of(context);
    final percent = (state.progress.clamp(0.0, 1.0) * 100).round();
    final fullSavedLabel = showSize && state.bytes > 0
        ? '$savedLabel · ${formatBytes(state.bytes)}'
        : savedLabel;

    final String label = switch (state.status) {
      BookOfflineStatus.saved => fullSavedLabel,
      BookOfflineStatus.downloading =>
        state.progress > 0 ? '$downloadingLabel · $percent%' : downloadingLabel,
      BookOfflineStatus.failed => failedLabel,
      BookOfflineStatus.notSaved => '',
    };

    final Color bgColor = switch (state.status) {
      BookOfflineStatus.saved => tokens.sidebar,
      BookOfflineStatus.downloading => tokens.card,
      BookOfflineStatus.failed => tokens.error.withValues(alpha: 0.14),
      BookOfflineStatus.notSaved => tokens.card,
    };

    final Color fgColor = switch (state.status) {
      BookOfflineStatus.saved => tokens.secondaryForeground,
      BookOfflineStatus.downloading => tokens.foreground,
      BookOfflineStatus.failed => tokens.error,
      BookOfflineStatus.notSaved => tokens.foreground,
    };

    final Widget leading = switch (state.status) {
      BookOfflineStatus.saved => Icon(
        QuarkIcons.check_circle_outline,
        size: compact ? 16 : 14,
        color: compact ? tokens.primary : fgColor,
      ),
      BookOfflineStatus.downloading =>
        state.progress > 0
            ? SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  key: ValueKey('${keyPrefix}_badge_progress'),
                  value: state.progress.clamp(0.0, 1.0),
                  strokeWidth: 2,
                  color: tokens.primary,
                  backgroundColor: tokens.border,
                ),
              )
            : const QuarkLoader(size: 14),
      BookOfflineStatus.failed => Icon(
        QuarkIcons.warning_amber,
        size: compact ? 16 : 14,
        color: tokens.error,
      ),
      BookOfflineStatus.notSaved => const SizedBox.shrink(),
    };

    final Widget content = compact
        ? DecoratedBox(
            key: ValueKey('${keyPrefix}_badge'),
            decoration: BoxDecoration(
              color: tokens.card,
              shape: BoxShape.circle,
              border: Border.all(color: tokens.border),
            ),
            child: Padding(padding: const EdgeInsets.all(4), child: leading),
          )
        : DecoratedBox(
            key: ValueKey('${keyPrefix}_badge'),
            decoration: BoxDecoration(
              color: bgColor,
              border: Border.all(color: tokens.border),
              borderRadius: BorderRadius.circular(tokens.radiusSm),
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: tokens.spacingSm,
                vertical: 3,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: tokens.spacingXs,
                children: [
                  leading,
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: fgColor,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );

    if (onTap == null) {
      return Semantics(label: label, excludeSemantics: compact, child: content);
    }

    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        mouseCursor: WidgetStateMouseCursor.clickable,
        borderRadius: BorderRadius.circular(tokens.radiusSm),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: kMinInteractiveDimension,
            minHeight: kMinInteractiveDimension,
          ),
          child: Center(widthFactor: 1, heightFactor: 1, child: content),
        ),
      ),
    );
  }
}
