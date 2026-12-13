import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_markup_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/photo_edit_dialogs.dart';
import 'package:quark/utils/quark_widget.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The markup editor (#4196): draw on a photo with a pen or a highlighter,
/// add arrows, rectangles and ellipses in a color and a width, add text
/// boxes (#4641) and change or move them, place the account's saved
/// signature (#4642), erase a mark, undo and redo, then **Save** over the
/// photo or **Save as copy**.
///
/// The first time the Signature tool is picked it opens the signature pad;
/// **Change signature** opens it again to redraw.
///
/// A photo marked up before opens with its saved marks, ready to change
/// (#4644).
///
/// It is a drill-down from the photo viewer, pushed over it. It pops with
/// the path of the file that holds the edit, or null when nothing was saved.
/// Leaving with changes asks first.
class PhotoMarkupPage extends StatefulWidget {
  const PhotoMarkupPage({
    required this.relPath,
    this.serial,
    this.controller,
    super.key,
  });

  /// The photo's path on its drive.
  final String relPath;

  /// The drive's serial, null for the internal one.
  final String? serial;

  /// Replaces the controller the page makes, for a test.
  final PhotoMarkupController? controller;

  @override
  State<PhotoMarkupPage> createState() => _PhotoMarkupPageState();
}

class _PhotoMarkupPageState extends State<PhotoMarkupPage> {
  late final PhotoMarkupController _controller =
      widget.controller ??
      PhotoMarkupController(relPath: widget.relPath, serial: widget.serial);

  @override
  void initState() {
    super.initState();
    _controller.load();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _cancel() async {
    if (_controller.hasChanges && !await confirmDiscardPhotoEdit(context)) {
      return;
    }
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _save({required bool asCopy}) async {
    try {
      final saved = await _controller.save(asCopy: asCopy);
      if (mounted) Navigator.of(context).pop(saved);
    } catch (e) {
      if (mounted) showMessage(context, Errors.photoEdit(e, 'save the photo'));
    }
  }

  /// Picks [tool], opening the signature pad when it is the signature and
  /// there is none yet.
  void _setTool(PhotoMarkupTool tool) {
    _controller.setTool(tool);
    if (tool == PhotoMarkupTool.signature && _controller.signature == null) {
      _drawSignature();
    }
  }

  /// Opens the signature pad, and saves what is drawn on it as the
  /// account's signature.
  Future<void> _drawSignature() async {
    _controller.clearSignatureError();
    await QuarkWidget.showDialog<void>(
      context,
      builder: (dialogContext) => ListenableBuilder(
        listenable: _controller,
        builder: (dialogContext, _) {
          final error = _controller.signatureError;
          return PhotoSignaturePad(
            isSaving: _controller.isSavingSignature,
            error: error == null
                ? null
                : Errors.message(error, 'save your signature'),
            onCancel: () => Navigator.of(dialogContext).pop(),
            onSave: (signature) async {
              if (await _controller.saveSignature(signature) &&
                  dialogContext.mounted) {
                Navigator.of(dialogContext).pop();
              }
            },
          );
        },
      ),
    );
  }

  /// Asks what a text box says, starting from [initial]: null when
  /// canceled, empty to remove a box that exists.
  Future<String?> _askText(String initial) => QuarkWidget.showDialog<String>(
    context,
    builder: (dialogContext) => PhotoMarkupTextDialog(
      initialText: initial,
      onSubmit: (text) => Navigator.of(dialogContext).pop(text),
      onCancel: () => Navigator.of(dialogContext).pop(),
    ),
  );

  Future<void> _placeText(Offset at) async {
    final text = await _askText('');
    if (mounted && text != null) _controller.addText(at, text);
  }

  Future<void> _editText(int index) async {
    final text = await _askText(_controller.marks[index].text);
    if (mounted && text != null) _controller.editText(index, text);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final controller = _controller;
        final loadError = controller.loadError;
        return PopScope(
          canPop: !controller.hasChanges && !controller.isSaving,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && !controller.isSaving) _cancel();
          },
          child: Scaffold(
            body: SafeArea(
              child: Column(
                children: [
                  Expanded(
                    flex: 3,
                    child: PhotoMarkupCanvas(
                      image: controller.preview,
                      error: loadError == null
                          ? null
                          : Errors.photoEdit(loadError, 'load the photo'),
                      marks: controller.marks,
                      tool: controller.tool,
                      color: controller.color,
                      width: controller.width,
                      onMarkDrawn: controller.addMark,
                      onMarkErased: controller.erase,
                      signature: controller.signature,
                      onSignaturePlaced: controller.placeSignature,
                      onTextPlaced: _placeText,
                      onTextTapped: _editText,
                      onTextMoved: controller.moveText,
                    ),
                  ),
                  Flexible(
                    flex: 2,
                    child: SingleChildScrollView(
                      child: PhotoMarkupControls(
                        tool: controller.tool,
                        color: controller.color,
                        width: controller.width,
                        onToolChanged: _setTool,
                        onColorChanged: controller.setColor,
                        onWidthChanged: controller.setWidth,
                        textSize: controller.textSize,
                        onTextSizeChanged: controller.setTextSize,
                        onUndo: controller.canUndo ? controller.undo : null,
                        onRedo: controller.canRedo ? controller.redo : null,
                        hasSignature: controller.signature != null,
                        onDrawSignature: _drawSignature,
                      ),
                    ),
                  ),
                  PhotoEditFinishBar(
                    hasChanges: controller.hasChanges && loadError == null,
                    isSaving: controller.isSaving,
                    onCancel: _cancel,
                    onSaveCopy: controller.canSaveCopy
                        ? () => _save(asCopy: true)
                        : null,
                    onSave: controller.canSaveOver
                        ? () => _save(asCopy: false)
                        : null,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
