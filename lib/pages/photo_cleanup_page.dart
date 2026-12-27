import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_cleanup_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/file_page_navigation.dart';
import 'package:quark/utils/quark_widget.dart';
import 'package:quark/utils/trash_config.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark/widgets/photos/photo_thumbnail.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The cleanup review (#3500): bursts, screenshots and very large videos in
/// one queue, for freeing space in one sitting. A drill-down from the
/// storage view at `/photos/cleanup`, so it has a back button rather than
/// the drawer.
///
/// Nothing is marked or deleted until the user chooses it, frame by frame
/// in a burst, which always keeps one. The confirmation says what moves to
/// the trash and what a burst's kept frame gains (#4185), and only after the
/// delete does the page say how much moved: space is never promised.
class PhotoCleanupPage extends StatefulWidget {
  /// Creates the page.
  const PhotoCleanupPage({super.key, this.controller});

  /// Overrides the controller, for a test. Null uses the real services.
  final PhotoCleanupController? controller;

  @override
  State<PhotoCleanupPage> createState() => _PhotoCleanupPageState();
}

class _PhotoCleanupPageState extends State<PhotoCleanupPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final PhotoCleanupController _controller =
      widget.controller ?? PhotoCleanupController();

  @override
  Future<void> refresh() => _controller.load();

  void _open(String id) {
    final item = _controller.itemFor(id);
    if (item == null) return;
    openFilePage(
      GoRouter.of(context),
      AppRoutes.viewFilePath(
        item.relPath,
        serial: item.serial,
        from: AppRoutes.photoCleanup,
      ),
    );
  }

  Future<void> _deleteSelected() async {
    final count = _controller.selectedIds.length;
    final confirmed = await QuarkWidget.showDialog<bool>(
      context,
      useRootNavigator: true,
      builder: (dialogContext) => ConfirmDeleteDialog(
        title: 'Delete $count ${count == 1 ? 'item' : 'items'}?',
        body: [
          '${count == 1 ? 'It moves' : 'They move'} to Trash. You can '
              'restore ${count == 1 ? 'it' : 'them'} for '
              '${TrashConfig.retentionDays} days.',
          ..._controller.carrySummary,
        ].join('\n\n'),
        keyPrefix: 'photo_cleanup_delete',
        onConfirm: () => Navigator.of(dialogContext).pop(true),
        onCancel: () => Navigator.of(dialogContext).pop(false),
      ),
    );
    if (confirmed != true || !mounted) return;
    final result = await _controller.deleteSelected();
    if (!mounted) return;
    final failed = result.failed;
    showMessage(
      context,
      failed > 0
          ? Errors.couldNot('delete $failed ${failed == 1 ? 'item' : 'items'}')
          : 'Moved ${StorageDevice.formatBytes(result.movedBytes)} to the '
                'trash. Empty the trash to free the space.',
    );
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final error = _controller.error;
        return Scaffold(
          key: const ValueKey('photo_cleanup_page'),
          appBar: const ChromeAppBar(title: Text('Clean up')),
          body: RefreshIndicator(
            onRefresh: manualRefresh,
            child: CleanupReviewList(
              bursts: _controller.bursts,
              burstTotal: _controller.burstTotal,
              screenshots: _controller.screenshots,
              screenshotTotal: _controller.screenshotTotal,
              largeVideos: _controller.largeVideos,
              largeVideoTotal: _controller.largeVideoTotal,
              selectedIds: _controller.selectedIds,
              selectedBytes: _controller.selectedBytes,
              isLoading: _controller.isLoading,
              isDeleting: _controller.isDeleting,
              error: error == null
                  ? null
                  : Errors.message(error, 'load the cleanup review'),
              thumbnailBuilder: (context, id) {
                final source = _controller.itemFor(id);
                return PhotoThumbnail(
                  url: _controller.thumbnailUrl(id),
                  path: source?.relPath,
                  serial: source?.serial,
                );
              },
              onOpen: _open,
              onToggle: _controller.toggle,
              onDeleteSelected: _deleteSelected,
              onClearSelection: _controller.clearSelection,
            ),
          ),
        );
      },
    );
  }
}
