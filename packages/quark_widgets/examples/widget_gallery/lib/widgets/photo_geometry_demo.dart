import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The photo geometry editor's canvas and controls together, over a drawn
/// grid. In the app the Quark draws the corrected preview; with no Quark
/// here the grid stays as drawn, so the demo shows the controls, the
/// updating loader while a slider rests, and the corners on the Corners
/// tool.
class PhotoGeometryDemo extends StatefulWidget {
  /// Creates the demo. [log] hears every change.
  const PhotoGeometryDemo({required this.log, super.key});

  /// The gallery's event log.
  final void Function(String) log;

  @override
  State<PhotoGeometryDemo> createState() => _PhotoGeometryDemoState();
}

class _PhotoGeometryDemoState extends State<PhotoGeometryDemo> {
  static const _sampleProfile = PhotoLensProfile(
    name: 'Canon EF 16-35mm f/2.8L USM',
    distortion: PhotoLensDistortion(
      model: PhotoLensDistortionModel.ptlens,
      a: 0.016,
      b: -0.032,
      c: -0.028,
      scale: 1.8027756377319946,
    ),
  );

  late final ui.Image _grid = _drawGrid();
  var _geometry = const PhotoGeometry(lensProfile: _sampleProfile);
  var _tool = PhotoGeometryTool.perspective;

  static ui.Image _drawGrid() {
    const w = 600.0, h = 400.0;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder)
      ..drawRect(
        const Rect.fromLTWH(0, 0, w, h),
        Paint()..color = const Color(0xFFE8E4DA),
      );
    final line = Paint()
      ..color = const Color(0xFF2B3A55)
      ..strokeWidth = 3;
    for (var x = 50.0; x < w; x += 50) {
      canvas.drawLine(Offset(x, 0), Offset(x, h), line);
    }
    for (var y = 50.0; y < h; y += 50) {
      canvas.drawLine(Offset(0, y), Offset(w, y), line);
    }
    return recorder.endRecording().toImageSync(w.toInt(), h.toInt());
  }

  @override
  void dispose() {
    _grid.dispose();
    super.dispose();
  }

  void _set(PhotoGeometry geometry) {
    widget.log('onChanged ${geometry.toJson()}');
    setState(() => _geometry = geometry);
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 640,
      child: Column(
        children: [
          Expanded(
            child: PhotoGeometryCanvas(
              image: _grid,
              geometry: _geometry,
              editingCorners: _tool == PhotoGeometryTool.corners,
              isUpdating: !_geometry.isIdentity,
              onCornersChanged: (c) => _set(
                _geometry.copyWith(vertical: 0, horizontal: 0, corners: c),
              ),
            ),
          ),
          PhotoGeometryControls(
            geometry: _geometry,
            tool: _tool,
            matchedLensProfile: _sampleProfile,
            onToolChanged: (t) {
              widget.log('onToolChanged ${t.name}');
              setState(() => _tool = t);
            },
            onChanged: _set,
          ),
        ],
      ),
    );
  }
}
