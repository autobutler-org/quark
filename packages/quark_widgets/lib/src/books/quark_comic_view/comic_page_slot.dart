import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/empty_state_widget.dart';

/// Builds the visual content of comic page [page].
typedef ComicPageBuilder = Widget Function(BuildContext context, int page);

/// Returns the uncompressed byte size of comic page [page], or null when
/// unknown. Used to refuse oversized images before decoding.
typedef ComicPageSizeCallback = int? Function(int page);

/// Renders one comic page or refuses it before invoking [pageBuilder] when its
/// declared byte length exceeds [maxImageBytes].
class ComicPageSlot extends StatelessWidget {
  /// Creates a slot for [page].
  const ComicPageSlot({
    required this.page,
    required this.maxImageBytes,
    required this.pageBuilder,
    this.sizeBytes,
    this.oversizedMessage,
    super.key,
  });

  /// Zero-based comic page index.
  final int page;

  /// Maximum allowed image size in bytes before refusing decode.
  final int maxImageBytes;

  /// Declared byte length of [page], or null if unknown.
  final int? sizeBytes;

  /// Caller-supplied builder for the page image.
  final ComicPageBuilder pageBuilder;

  /// Optional message shown when [sizeBytes] exceeds [maxImageBytes].
  final String? oversizedMessage;

  @override
  Widget build(BuildContext context) {
    final size = sizeBytes;
    if (size != null && size > maxImageBytes) {
      return Center(
        key: ValueKey('comic_page_too_large_$page'),
        child: EmptyStateWidget(
          icon: QuarkIcons.error_outline,
          headline: oversizedMessage ?? 'This page is too large to display',
        ),
      );
    }
    return KeyedSubtree(
      key: ValueKey('comic_page_$page'),
      child: pageBuilder(context, page),
    );
  }
}
