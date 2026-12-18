import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/comic_reader_controller.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/book_reader/book_reader_refusal.dart';
import 'package:quark/widgets/book_reader/comic_reader_page_view.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The comic reader's main surface (#4909): disconnected view when the Quark is
/// unreachable, [BookReaderRefusal] for a malformed or oversized archive, and
/// otherwise [QuarkComicView] wired to [controller].
class ComicReaderBody extends StatelessWidget {
  /// State behind the comic reader.
  final ComicReaderController controller;

  /// Programmatic page-turn controller for [QuarkComicView].
  final QuarkComicViewController? viewController;

  /// Called when the middle third of the page is tapped to toggle chrome bars.
  final VoidCallback onToggleBars;

  /// Downloads the CBZ file to the device.
  final VoidCallback onDownload;

  /// Opens the CBZ file in another app; null on web.
  final VoidCallback? onOpenWith;

  const ComicReaderBody({
    required this.controller,
    required this.onToggleBars,
    required this.onDownload,
    this.onOpenWith,
    this.viewController,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final error = controller.error;
    final refusal = controller.refusal;
    if (error != null && isQuarkUnreachableError(error)) {
      return QuarkDisconnectedView(
        hostAddress: AppSettings.instance.activeHost,
        onRetry: controller.load,
      );
    }
    if (refusal != null) {
      return BookReaderRefusal(
        code: refusal,
        onDownload: onDownload,
        onOpenWith: onOpenWith,
      );
    }
    return QuarkComicView(
      key: ObjectKey(controller.manifest),
      pageCount: controller.pageCount,
      layoutMode: controller.layoutMode,
      rightToLeft: controller.rightToLeft,
      initialPage: controller.startPage,
      maxImageBytes: controller.maxImageBytes,
      pageSizeBytes: controller.pageSizeBytes,
      isLoading: controller.isLoading,
      error: error == null ? null : Errors.message(error, 'open the comic'),
      onRetry: controller.load,
      controller: viewController,
      onPageChanged: controller.onPageChanged,
      onPreloadPage: controller.preloadPage,
      onCenterTap: controller.isLoading || error != null ? null : onToggleBars,
      pageBuilder: (context, page) {
        if (controller.bytesOf(page) == null &&
            controller.pageError(page) == null) {
          controller.ensurePage(page);
        }
        return ComicReaderPageView(
          page: page,
          bytes: controller.bytesOf(page),
          error: controller.pageError(page),
          layoutMode: controller.layoutMode,
          onRetry: () => controller.retryPage(page),
        );
      },
    );
  }
}
