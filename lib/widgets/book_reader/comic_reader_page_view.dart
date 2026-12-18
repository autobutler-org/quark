import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Renders one comic page image from memory bytes, a loading indicator while
/// fetching, or an error state with Retry (#4909).
class ComicReaderPageView extends StatelessWidget {
  /// Zero-based comic page index.
  final int page;

  /// Loaded image bytes, or null while loading / failed.
  final Uint8List? bytes;

  /// Error encountered fetching this page, or null.
  final Object? error;

  /// Active layout mode, which chooses [BoxFit.fitWidth] vs [BoxFit.contain].
  final ComicLayoutMode layoutMode;

  /// Called when Retry is tapped after an error.
  final VoidCallback onRetry;

  const ComicReaderPageView({
    required this.page,
    required this.bytes,
    required this.error,
    required this.layoutMode,
    required this.onRetry,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final data = bytes;
    if (data != null) {
      final fitWidth =
          layoutMode == ComicLayoutMode.fitWidth ||
          layoutMode == ComicLayoutMode.continuous;
      return Image.memory(
        data,
        fit: fitWidth ? BoxFit.fitWidth : BoxFit.contain,
        width: fitWidth ? double.infinity : null,
        gaplessPlayback: true,
        semanticLabel: 'Page ${page + 1}',
        errorBuilder: (context, err, stack) => EmptyStateWidget(
          icon: QuarkIcons.error_outline,
          headline: Errors.message(err, 'display this page'),
        ),
      );
    }
    if (error != null) {
      return Center(
        child: EmptyStateWidget(
          icon: QuarkIcons.error_outline,
          headline: Errors.message(error, 'load this page'),
          action: FilledButton(
            key: ValueKey('comic_page_retry_$page'),
            onPressed: onRetry,
            child: const Text('Retry'),
          ),
        ),
      );
    }
    return const SizedBox(height: 320, child: Center(child: QuarkLoader()));
  }
}
