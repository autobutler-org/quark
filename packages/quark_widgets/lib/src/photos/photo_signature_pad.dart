import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/photo_markup_signature.dart';
import '../theme/quark_tokens.dart';
import 'photo_signature_pad/photo_signature_pad_painter.dart';

/// The pad where a person draws the signature the markup editor places on
/// photos (#4642): a box [PhotoMarkupSignature.padAspect] times as wide as
/// it is high, with a line to sign on, and Clear, Cancel and Save.
///
/// A drag draws a stroke and a tap a dot, with mouse, touch or a stylus.
/// Save hands [onSave] a [PhotoMarkupSignature] of the strokes, in
/// fractions of the box and thinned to what the Quark keeps; it stays off
/// until something is drawn. Past [PhotoMarkupSignature.maxStrokes] strokes
/// the pad draws no more.
///
/// It does not close itself: the caller pops it once the signature is
/// saved. While the save is on its way the caller passes [isSaving], which
/// disables every button, and a refusal comes back as [error], composed by
/// the caller. The strokes are [State] because they are the pad's own input,
/// thrown away when it closes, as a text field's text would be.
///
/// Key prefixes: `photo_signature_pad_area`, `photo_signature_pad_clear`,
/// `photo_signature_pad_cancel` and `photo_signature_pad_save`.
///
/// ```dart
/// showDialog<void>(
///   context: context,
///   builder: (ctx) => PhotoSignaturePad(
///     isSaving: controller.isSavingSignature,
///     onSave: (s) => controller.saveSignature(s).then((_) => Navigator.of(ctx).pop()),
///     onCancel: () => Navigator.of(ctx).pop(),
///   ),
/// );
/// ```
class PhotoSignaturePad extends StatefulWidget {
  /// Creates the pad.
  const PhotoSignaturePad({
    required this.onSave,
    required this.onCancel,
    this.isSaving = false,
    this.error,
    super.key,
  });

  /// Called with the signature drawn when Save is tapped.
  final ValueChanged<PhotoMarkupSignature> onSave;

  /// Called when Cancel is tapped.
  final VoidCallback onCancel;

  /// Whether the signature is being saved. Disables every button.
  final bool isSaving;

  /// Why the last save failed, composed by the caller. Shown under the box.
  final String? error;

  /// How far apart on screen a stroke's points are, at least.
  static const traceStep = 2.0;

  @override
  State<PhotoSignaturePad> createState() => _PhotoSignaturePadState();
}

class _PhotoSignaturePadState extends State<PhotoSignaturePad> {
  List<List<Offset>> _strokes = const [];

  /// The drawing area, measured when a gesture lands: a dialog asks its
  /// content for its intrinsic width, which a LayoutBuilder cannot answer.
  final _area = GlobalKey();

  Size get _size => _area.currentContext?.size ?? Size.zero;

  Offset _fraction(Offset local, Size size) => Offset(
    (local.dx / size.width).clamp(0.0, 1.0),
    (local.dy / size.height).clamp(0.0, 1.0),
  );

  bool get _full => _strokes.length >= PhotoMarkupSignature.maxStrokes;

  void _start(Offset local) {
    final size = _size;
    if (_full || widget.isSaving || size.isEmpty) return;
    setState(
      () => _strokes = [
        ..._strokes,
        [_fraction(local, size)],
      ],
    );
  }

  void _move(Offset local) {
    final size = _size;
    if (_strokes.isEmpty || widget.isSaving || size.isEmpty) return;
    final p = _fraction(local, size);
    final stroke = _strokes.last;
    final moved = Offset(
      (p.dx - stroke.last.dx) * size.width,
      (p.dy - stroke.last.dy) * size.height,
    );
    if (moved.distance < PhotoSignaturePad.traceStep) return;
    setState(
      () => _strokes = [
        ..._strokes.sublist(0, _strokes.length - 1),
        [...stroke, p],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = widget.error;
    final busy = widget.isSaving;
    final drawn = _strokes.isNotEmpty;
    // Not scrollable: a scroll view would take vertical strokes as scrolls.
    return AlertDialog(
      title: const Text('Draw your signature'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: PhotoMarkupSignature.padAspect,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: tokens.card,
                  border: Border.all(color: tokens.border),
                  borderRadius: BorderRadius.circular(tokens.radiusMd),
                ),
                child: Semantics(
                  label: 'Signature pad',
                  child: GestureDetector(
                    key: const ValueKey('photo_signature_pad_area'),
                    behavior: HitTestBehavior.opaque,
                    dragStartBehavior: DragStartBehavior.down,
                    onTapUp: (d) => _start(d.localPosition),
                    onPanStart: (d) => _start(d.localPosition),
                    onPanUpdate: (d) => _move(d.localPosition),
                    child: CustomPaint(
                      key: _area,
                      painter: PhotoSignaturePadPainter(
                        strokes: _strokes,
                        ink: tokens.cardForeground,
                        guide: tokens.border,
                        width: PhotoMarkupSignature.defaultWidth,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            SizedBox(height: tokens.spacingSm),
            Text(
              'Sign with your finger, a pen or the mouse. You can place it '
              'on any photo after this.',
              style: TextStyle(color: tokens.mutedForeground),
            ),
            if (error != null) ...[
              SizedBox(height: tokens.spacingSm),
              Text(error, style: TextStyle(color: tokens.error)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('photo_signature_pad_clear'),
          onPressed: busy || !drawn
              ? null
              : () => setState(() => _strokes = const []),
          child: const Text('Clear'),
        ),
        TextButton(
          key: const ValueKey('photo_signature_pad_cancel'),
          onPressed: busy ? null : widget.onCancel,
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('photo_signature_pad_save'),
          onPressed: busy || !drawn
              ? null
              : () => widget.onSave(PhotoMarkupSignature.fromStrokes(_strokes)),
          child: busy ? const QuarkLoader(size: 20) : const Text('Save'),
        ),
      ],
    );
  }
}
