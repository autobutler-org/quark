import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/image_viewer/section.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Caption section of the photo viewer's info panel (#4176): the
/// sentence that describes the photo, shared by every account that can open
/// it.
///
/// With [canEdit] it is a text field holding the typed [caption]. It is
/// saved through [onSave] when the field loses focus or Enter is pressed,
/// never per keystroke, and only when the text changed; saving it blank
/// removes the typed caption. While nothing is typed the field shows
/// [embeddedCaption], the caption the file carries, as its hint, marked as
/// coming from the file. Without [canEdit] the caption shows as text, and an
/// empty one leaves the section out of the caller's list (see [shows]).
///
/// Keys: `photo_info_caption_field` on the field, `photo_info_caption_text`
/// on the read-only caption, `photo_info_caption_from_file` on the "From the
/// file" note, and `photo_info_caption_error` on the error line.
///
/// ```dart
/// PhotoCaptionSection(
///   caption: metadata.caption,
///   embeddedCaption: metadata.embeddedCaption,
///   canEdit: metadata.canEditCaption,
///   onSave: saveCaption,
/// );
/// ```
class PhotoCaptionSection extends StatefulWidget {
  /// Creates the section for one photo. Give it a key per photo, so moving
  /// to the next photo starts a fresh field.
  const PhotoCaptionSection({
    required this.caption,
    required this.embeddedCaption,
    required this.canEdit,
    required this.onSave,
    this.saving = false,
    this.error,
    super.key,
  });

  /// The caption typed onto the photo in Quark, empty for none.
  final String caption;

  /// The caption the file carries, empty for none.
  final String embeddedCaption;

  /// Whether the viewer may change the caption.
  final bool canEdit;

  /// Called with the field's text, trimmed, when it is committed changed.
  final ValueChanged<String> onSave;

  /// Whether a save is in flight; the field shows a loader meanwhile.
  final bool saving;

  /// A user-facing message for a save that failed, or null.
  final String? error;

  /// The longest caption the Quark keeps, in characters.
  static const maxLength = 2000;

  /// Whether the section has anything to show: a field to type in, or a
  /// caption to read.
  static bool shows({
    required String caption,
    required String embeddedCaption,
    required bool canEdit,
  }) => canEdit || caption.isNotEmpty || embeddedCaption.isNotEmpty;

  @override
  State<PhotoCaptionSection> createState() => _PhotoCaptionSectionState();
}

class _PhotoCaptionSectionState extends State<PhotoCaptionSection> {
  late final TextEditingController _text = TextEditingController(
    text: widget.caption,
  );
  final FocusNode _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocusChanged);
  }

  @override
  void didUpdateWidget(PhotoCaptionSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A save landed, or the metadata loaded: show it unless it is being
    // typed over.
    if (oldWidget.caption != widget.caption && !_focus.hasFocus) {
      _text.text = widget.caption;
    }
  }

  @override
  void dispose() {
    _focus
      ..removeListener(_onFocusChanged)
      ..dispose();
    _text.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    if (!_focus.hasFocus) _commit();
  }

  void _commit() {
    final text = _text.text.trim();
    if (text != widget.caption) widget.onSave(text);
  }

  @override
  Widget build(BuildContext context) {
    const muted = TextStyle(color: Colors.white70, fontSize: 12);
    final shown = widget.caption.isNotEmpty
        ? widget.caption
        : widget.embeddedCaption;
    final fromFile =
        widget.caption.isEmpty && widget.embeddedCaption.isNotEmpty;
    final error = widget.error;
    return Section(
      title: 'Caption',
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: widget.canEdit
              ? TextField(
                  key: const ValueKey('photo_info_caption_field'),
                  controller: _text,
                  focusNode: _focus,
                  minLines: 1,
                  maxLines: 4,
                  maxLength: PhotoCaptionSection.maxLength,
                  textInputAction: TextInputAction.done,
                  textCapitalization: TextCapitalization.sentences,
                  style: const TextStyle(color: Colors.white, fontSize: 14),
                  cursorColor: Colors.white,
                  onSubmitted: (_) => _focus.unfocus(),
                  decoration: InputDecoration(
                    isDense: true,
                    counterText: '',
                    hintText: fromFile
                        ? widget.embeddedCaption
                        : 'Add a caption',
                    hintStyle: const TextStyle(color: Colors.white54),
                    hintMaxLines: 4,
                    suffixIcon: widget.saving
                        ? const Padding(
                            padding: EdgeInsets.all(12),
                            child: QuarkLoader(size: 16),
                          )
                        : null,
                  ),
                )
              : Text(
                  shown,
                  key: const ValueKey('photo_info_caption_text'),
                  style: const TextStyle(color: Colors.white, fontSize: 14),
                ),
        ),
        if (fromFile)
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Text(
              'From the file',
              key: ValueKey('photo_info_caption_from_file'),
              style: muted,
            ),
          ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              error,
              key: const ValueKey('photo_info_caption_error'),
              style: muted,
            ),
          ),
      ],
    );
  }
}
