import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The retouch editor's canvas and controls together, over a drawn sign with
/// a house number, so drawing a region shows it blurred or pixelated the way
/// the Quark saves it, and painting a clone stroke copies the sky over the
/// number.
class PhotoRetouchDemo extends StatefulWidget {
  /// Creates the demo. [log] hears every change.
  const PhotoRetouchDemo({required this.log, super.key});

  /// The gallery's event log.
  final void Function(String) log;

  @override
  State<PhotoRetouchDemo> createState() => _PhotoRetouchDemoState();
}

class _PhotoRetouchDemoState extends State<PhotoRetouchDemo> {
  static const _w = 480, _h = 320;
  Uint8List? _pixels;
  ui.Image? _shown;
  var _regions = <PhotoRetouchRegion>[];
  var _undone = <PhotoRetouchRegion>[];
  int? _selected;
  var _effect = PhotoRetouchEffect.pixelate;
  var _shape = PhotoRetouchShape.rectangle;
  var _strength = 0.0;
  var _brush = const PhotoRetouchBrush(size: 0.08);
  Offset? _source;
  var _picking = false;

  /// Whether the next tap picks where a clone copies from.
  bool get _pickingSource => _effect.hasBrush && (_picking || _source == null);

  /// The shape a drag draws: red eye locks it to an ellipse, clone to a
  /// stroke.
  PhotoRetouchShape get _drawn => _effect.lockedShape ?? _shape;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder)
      ..drawRect(
        Rect.fromLTWH(0, 0, _w.toDouble(), _h.toDouble()),
        Paint()..color = const Color(0xFF9DB7C9),
      )
      ..drawRect(
        const Rect.fromLTWH(140, 100, 200, 110),
        Paint()..color = const Color(0xFF1E3A5F),
      );
    final text = TextPainter(
      text: const TextSpan(
        text: '1428',
        style: TextStyle(
          color: Color(0xFFFFFFFF),
          fontSize: 64,
          fontWeight: FontWeight.w700,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    text.paint(canvas, const Offset(160, 115));
    final image = recorder.endRecording().toImageSync(_w, _h);
    final data = await image.toByteData();
    if (!mounted || data == null) return;
    _pixels = data.buffer.asUint8List();
    _shown = image;
    setState(() {});
  }

  Future<void> _render() async {
    final pixels = _pixels;
    if (pixels == null) return;
    final rendered = PhotoRetouchRenderer.render(pixels, _w, _h, _regions);
    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      rendered,
      _w,
      _h,
      ui.PixelFormat.rgba8888,
      completer.complete,
    );
    final image = await completer.future;
    if (!mounted) return;
    setState(() {
      _shown?.dispose();
      _shown = image;
    });
  }

  void _setRegions(List<PhotoRetouchRegion> regions) {
    setState(() {
      _regions = regions;
      _selected = null;
    });
    unawaited(_render());
  }

  @override
  void dispose() {
    _shown?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final selected = _selected;
    return SizedBox(
      height: 760,
      child: Column(
        children: [
          Expanded(
            child: PhotoRetouchCanvas(
              image: _shown,
              regions: _regions,
              selected: selected,
              shape: _drawn,
              source: _source,
              brushSize: _brush.size,
              pickingSource: _pickingSource,
              onSourcePicked: (p) {
                widget.log('onSourcePicked $p');
                setState(() {
                  _source = p;
                  _picking = false;
                });
              },
              onRegionDrawn: (points) {
                widget.log('onRegionDrawn ${points.length} points');
                final source = _source;
                final clone = _effect.hasBrush;
                if (clone && source == null) return;
                _undone = [];
                _setRegions([
                  ..._regions,
                  PhotoRetouchRegion(
                    effect: _effect,
                    shape: _drawn,
                    points: points,
                    strength: clone ? 0 : _strength,
                    brush: clone ? _brush : null,
                    offset: clone ? source! - points.first : null,
                  ),
                ]);
              },
              onRegionTapped: (i) {
                widget.log('onRegionTapped $i');
                setState(() => _selected = i);
              },
            ),
          ),
          PhotoRetouchControls(
            effect: _effect,
            shape: _shape,
            strength: _strength,
            onEffectChanged: (e) {
              widget.log('onEffectChanged ${e.name}');
              setState(() => _effect = e);
            },
            onShapeChanged: (s) {
              widget.log('onShapeChanged ${s.name}');
              setState(() => _shape = s);
            },
            onStrengthChanged: (v) => setState(() => _strength = v),
            brush: _brush,
            onBrushChanged: (b) => setState(() => _brush = b),
            pickingSource: _pickingSource,
            onPickSource: () {
              widget.log('onPickSource');
              setState(() => _picking = true);
            },
            onUndo: _regions.isEmpty
                ? null
                : () {
                    widget.log('onUndo');
                    _undone = [..._undone, _regions.last];
                    _setRegions(_regions.sublist(0, _regions.length - 1));
                  },
            onRedo: _undone.isEmpty
                ? null
                : () {
                    widget.log('onRedo');
                    final redo = _undone.last;
                    _undone = _undone.sublist(0, _undone.length - 1);
                    _setRegions([..._regions, redo]);
                  },
            onRemoveSelected: selected == null
                ? null
                : () {
                    widget.log('onRemoveSelected $selected');
                    _undone = [];
                    _setRegions([..._regions]..removeAt(selected));
                  },
          ),
        ],
      ),
    );
  }
}
