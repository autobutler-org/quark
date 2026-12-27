import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark/controllers/duplicates_controller.dart';
import 'package:quark/controllers/photo_index_controller.dart';
import 'package:quark/utils/auto_refresh_mixin.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/quark_widget.dart';
import 'package:quark/utils/trash_config.dart';
import 'package:quark/widgets/photos/photo_index_status_section.dart';
import 'package:quark/widgets/photos/photo_thumbnail.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Photos that duplicate each other, for picking which copies to keep
/// (#1666). A drill-down from Photos at `/photos/duplicates`, so it has a
/// back button rather than the drawer. When a picture is saved in several
/// formats, the bar offers which format to keep.
///
/// Nothing is marked until the user marks it or taps Select suggested, and
/// the confirmation names every marked copy before any is deleted (#3362).
/// Deleting a copy merges it into the copy its group keeps, and the
/// confirmation says which favorites and album memberships move there
/// (#4185).
class PhotoDuplicatesPage extends StatefulWidget {
  const PhotoDuplicatesPage({super.key, this.controller, this.indexController});

  /// Overrides the controller, for a test. Null uses the real services.
  final DuplicatesController? controller;

  /// Overrides the index status controller, for a test. Null uses the real
  /// services.
  final PhotoIndexController? indexController;

  @override
  State<PhotoDuplicatesPage> createState() => _PhotoDuplicatesPageState();
}

class _PhotoDuplicatesPageState extends State<PhotoDuplicatesPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  late final DuplicatesController _controller =
      widget.controller ?? DuplicatesController();

  @override
  Future<void> refresh() => _controller.load();

  Future<void> _deleteSelected() async {
    final photos = _controller.selectedPhotos;
    // What each kept copy gains (#4185): favorites and albums are carried
    // over rather than lost with the copy.
    final body = [
      '${photos.length == 1 ? 'It moves' : 'They move'} to Trash. You '
          'can restore ${photos.length == 1 ? 'it' : 'them'} for '
          '${TrashConfig.retentionDays} days.',
      ..._controller.carrySummary,
    ].join('\n\n');
    final confirmed = await QuarkWidget.showDialog<bool>(
      context,
      useRootNavigator: true,
      builder: (dialogContext) => DuplicateDeleteDialog(
        photos: photos,
        body: body,
        onConfirm: () => Navigator.of(dialogContext).pop(true),
        onCancel: () => Navigator.of(dialogContext).pop(false),
      ),
    );
    if (confirmed != true || !mounted) return;
    final failed = await _controller.deleteSelected();
    if (!mounted || failed == 0) return;
    showMessage(
      context,
      Errors.couldNot('delete $failed ${failed == 1 ? 'photo' : 'photos'}'),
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
        final formats = _controller.formats;
        return Scaffold(
          key: const ValueKey('photo_duplicates_page'),
          appBar: ChromeAppBar(
            title: const Text('Duplicates'),
            actions: [
              if (formats.isNotEmpty)
                DuplicateFormatButton(
                  formats: formats,
                  preferred: _controller.preferredFormat,
                  onChanged: _controller.setPreferredFormat,
                ),
            ],
          ),
          body: Column(
            children: [
              PhotoIndexStatusSection(controller: widget.indexController),
              Expanded(
                child: RefreshIndicator(
                  onRefresh: manualRefresh,
                  child: DuplicateGroupList(
                    groups: _controller.groups,
                    selectedIds: _controller.selectedIds,
                    isLoading: _controller.isLoading,
                    isDeleting: _controller.isDeleting,
                    error: error == null
                        ? null
                        : Errors.message(error, 'find duplicate photos'),
                    thumbnailBuilder: (context, photo) => PhotoThumbnail(
                      url: _controller.thumbnailUrl(photo.id),
                      path: _controller.thumbnailSource(photo.id)?.path,
                      serial: _controller.thumbnailSource(photo.id)?.serial,
                    ),
                    onToggle: _controller.toggle,
                    onDeleteSelected: _deleteSelected,
                    onSelectSuggested: _controller.hasSuggestions
                        ? _controller.selectSuggested
                        : null,
                    onClearSelection: _controller.clearSelection,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
