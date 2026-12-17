import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/file_tags_controller.dart';
import 'package:quark/models/photo_tag.dart';
import 'package:quark/services/file_tags_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Tags one file or folder, or a multi-select batch (#337): a [PhotoTagEditor]
/// over [controller] in a bottom sheet.
///
/// For one item the editor lists the caller's tags on it from
/// [FileTagsController.loadItem]. For many items it lists the tags added while
/// the sheet is open, and removing one takes it off every selected item.
///
/// [show] completes with whether any tag changed so the caller can refresh a
/// tag-filtered listing.
class FileTagSheet extends StatefulWidget {
  /// Creates the sheet's body for [files].
  const FileTagSheet({
    required this.controller,
    required this.files,
    required this.onChanged,
    super.key,
  }) : _onPending = null;

  const FileTagSheet._({
    required this.controller,
    required this.files,
    required this.onChanged,
    required ValueChanged<Future<void>> onPending,
  }) : _onPending = onPending;

  /// Shows the tag editor for [files] in a sheet titled "Tags", completing
  /// with whether any tag changed.
  static Future<bool> show(
    BuildContext context, {
    required FileTagsController controller,
    required List<FileTagTarget> files,
  }) async {
    if (files.isEmpty) return false;
    final loadsItem = files.length == 1 && controller.item != files.single;
    if (!controller.hasLoaded) controller.load();
    if (loadsItem) controller.loadItem(files.single);
    var changed = false;
    Future<void>? inFlight;
    await showQuarkSheet<void>(
      context,
      title: 'Tags',
      builder: (_) => FileTagSheet._(
        controller: controller,
        files: files,
        onChanged: () => changed = true,
        onPending: (future) => inFlight = future,
      ),
    );
    await inFlight;
    if (loadsItem) controller.clearItem();
    return changed;
  }

  /// The tags controller backing this sheet.
  final FileTagsController controller;

  /// The files or folders being tagged.
  final List<FileTagTarget> files;

  /// Called after a tag was added or removed.
  final VoidCallback onChanged;

  final ValueChanged<Future<void>>? _onPending;

  @override
  State<FileTagSheet> createState() => _FileTagSheetState();
}

class _FileTagSheetState extends State<FileTagSheet> {
  final List<PhotoTag> _added = [];
  String? _error;

  bool get _single => widget.files.length == 1;

  Future<void> _change({
    List<String> add = const [],
    List<int> remove = const [],
  }) {
    final future = _apply(add: add, remove: remove);
    widget._onPending?.call(future);
    return future;
  }

  Future<void> _apply({
    List<String> add = const [],
    List<int> remove = const [],
  }) async {
    try {
      final applied = await widget.controller.apply(
        widget.files,
        add: add,
        remove: remove,
      );
      if (applied == null) return;
      widget.onChanged();
      if (!mounted) return;
      setState(() {
        _error = null;
        _added.removeWhere((tag) => remove.contains(tag.id));
        for (final tag in applied.tags) {
          if (!_added.any((other) => other.id == tag.id)) _added.add(tag);
        }
      });
    } catch (e) {
      if (mounted) {
        setState(() => _error = Errors.fileTag(e, 'tag the files'));
      }
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final controller = widget.controller;
      final itemError = controller.itemError;
      return PhotoTagEditor(
        photoCount: widget.files.length,
        pluralItemLabel: 'items',
        tags: _single
            ? controller.itemTagItems
            : [
                for (final tag in _added)
                  PhotoTagItem(id: '${tag.id}', name: tag.name),
              ],
        suggestions: controller.tagItems,
        error:
            _error ??
            (_single && itemError != null
                ? Errors.fileTag(itemError, "load the item's tags")
                : null),
        onAdd: (name) => _change(add: [name]),
        onRemove: (tag) => _change(remove: [int.parse(tag.id)]),
      );
    },
  );
}
