import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_storage_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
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

/// Where the photo and video space went (#4189): how much photos and videos
/// take on each drive, the same per account for an admin, what the trash
/// holds, and the biggest items, largest first. A drill-down from Photos at
/// `/photos/storage`, so it has a back button rather than the drawer.
///
/// Tapping an item opens it in the viewer, which closes back here. Marked
/// items move to the trash after a confirmation, and only then does the page
/// say how much moved: space is never promised beforehand.
class PhotoStoragePage extends StatefulWidget {
  /// Creates the page.
  const PhotoStoragePage({super.key, this.controller});

  /// Overrides the controller, for a test. Null uses the real services.
  final PhotoStorageController? controller;

  @override
  State<PhotoStoragePage> createState() => _PhotoStoragePageState();
}

class _PhotoStoragePageState extends State<PhotoStoragePage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final PhotoStorageController _controller =
      widget.controller ?? PhotoStorageController();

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
        from: AppRoutes.photoStorage,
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
        body:
            '${count == 1 ? 'It moves' : 'They move'} to Trash. You can '
            'restore ${count == 1 ? 'it' : 'them'} for '
            '${TrashConfig.retentionDays} days.',
        keyPrefix: 'photo_storage_delete',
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
      listenable: Listenable.merge([_controller, AppSettings.instance.apps]),
      builder: (context, _) {
        final error = _controller.error;
        return Scaffold(
          key: const ValueKey('photo_storage_page'),
          appBar: const ChromeAppBar(title: Text('Storage')),
          body: RefreshIndicator(
            onRefresh: manualRefresh,
            child: LargeMediaList(
              header: PhotoStorageSummary(
                drives: _controller.drives,
                accounts: _controller.accounts,
                trashBytes: _controller.trashBytes,
                onOpenTrash: AppSettings.instance.hasApp(AppId.files)
                    ? () => context.go(AppRoutes.trash)
                    : null,
                onOpenDuplicates: () => context.go(AppRoutes.photoDuplicates),
                onOpenCleanup: () => context.go(AppRoutes.photoCleanup),
              ),
              items: _controller.items,
              selectedIds: _controller.selectedIds,
              isLoading: _controller.isLoading,
              isLoadingMore: _controller.isLoadingMore,
              isDeleting: _controller.isDeleting,
              error: error == null
                  ? null
                  : Errors.message(error, 'load your photo storage'),
              thumbnailBuilder: (context, item) {
                final source = _controller.itemFor(item.id);
                return PhotoThumbnail(
                  url: _controller.thumbnailUrl(item.id),
                  path: source?.relPath,
                  serial: source?.serial,
                );
              },
              onOpen: _open,
              onToggle: _controller.toggle,
              onDeleteSelected: _deleteSelected,
              onClearSelection: _controller.clearSelection,
              onLoadMore: _controller.hasMore ? _controller.loadMore : null,
            ),
          ),
        );
      },
    );
  }
}
