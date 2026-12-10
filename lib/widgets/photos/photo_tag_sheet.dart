import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_tags_controller.dart';
import 'package:quark/models/photo_tag.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Tags one photo or many (#3567): a [PhotoTagEditor] over [controller], in
/// a bottom sheet.
///
/// For one photo the editor lists every account's tags on it, another
/// account's read-only with its owner's name, from
/// [PhotoTagsController.loadPhoto]. For many there is no one list of what
/// they carry, so it lists the tags added while the sheet is open, and
/// removing one takes it off every photo. The account's tags are the
/// suggestions. A failed add or remove shows in the editor, worded by
/// [Errors.photoTag].
///
/// [show] completes with whether any tag went on or came off, so the caller
/// can list a tag-filtered grid again.
///
/// Key prefixes: none of its own; the editor's carry theirs.
///
/// ```dart
/// final changed = await PhotoTagSheet.show(
///   context,
///   controller: tags,
///   photos: [(serial: '', relPath: 'Photos/beach.jpg')],
/// );
/// ```
class PhotoTagSheet extends StatefulWidget {
  /// Creates the sheet's body for [photos].
  const PhotoTagSheet({
    required this.controller,
    required this.photos,
    required this.onChanged,
    super.key,
  }) : _onPending = null;

  const PhotoTagSheet._({
    required this.controller,
    required this.photos,
    required this.onChanged,
    required ValueChanged<Future<void>> onPending,
  }) : _onPending = onPending;

  /// Shows the editor for [photos] in a sheet titled "Tags", and completes
  /// with whether any tag changed. Does nothing for no photos.
  static Future<bool> show(
    BuildContext context, {
    required PhotoTagsController controller,
    required List<PhotoTagTarget> photos,
  }) async {
    if (photos.isEmpty) return false;
    // A viewer already showing the one photo keeps it once the sheet closes.
    final loadsPhoto = photos.length == 1 && controller.photo != photos.single;
    if (!controller.hasLoaded) controller.load();
    if (loadsPhoto) controller.loadPhoto(photos.single);
    var changed = false;
    Future<void>? inFlight;
    await showQuarkSheet<void>(
      context,
      title: 'Tags',
      builder: (_) => PhotoTagSheet._(
        controller: controller,
        photos: photos,
        onChanged: () => changed = true,
        onPending: (future) => inFlight = future,
      ),
    );
    await inFlight;
    if (loadsPhoto) controller.clearPhoto();
    return changed;
  }

  /// The tags, the photo's included, and the calls that change them.
  final PhotoTagsController controller;

  /// The photos being tagged.
  final List<PhotoTagTarget> photos;

  /// Called after a tag went on or came off.
  final VoidCallback onChanged;

  final ValueChanged<Future<void>>? _onPending;

  @override
  State<PhotoTagSheet> createState() => _PhotoTagSheetState();
}

/// The tags added to many photos while the sheet is open, and the editor's
/// error.
class _PhotoTagSheetState extends State<PhotoTagSheet> {
  /// The tags added while open, for many photos.
  final List<PhotoTag> _added = [];

  /// The last add or remove that failed, worded for the editor.
  String? _error;

  bool get _single => widget.photos.length == 1;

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
        widget.photos,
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
        setState(() => _error = Errors.photoTag(e, 'tag the photos'));
      }
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final controller = widget.controller;
      final photoError = controller.photoError;
      return PhotoTagEditor(
        photoCount: widget.photos.length,
        tags: _single
            ? controller.photoTagItems
            : [
                for (final tag in _added)
                  PhotoTagItem(id: '${tag.id}', name: tag.name),
              ],
        suggestions: controller.tagItems,
        error:
            _error ??
            (_single && photoError != null
                ? Errors.photoTag(photoError, 'load the photo\'s tags')
                : null),
        onAdd: (name) => _change(add: [name]),
        onRemove: (tag) => _change(remove: [int.parse(tag.id)]),
      );
    },
  );
}
