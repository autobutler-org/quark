import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The markup editor's canvas and controls together, over a drawn landscape,
/// so drawing with each tool shows the mark the way the Quark saves it, the
/// text tool places, changes and moves a box through [PhotoMarkupTextDialog],
/// the signature tool places a sample signature, and the eraser takes a whole
/// mark back off. One line starts drawn with pen pressure, which a mouse
/// cannot make.
class PhotoMarkupDemo extends StatefulWidget {
  /// Creates the demo. [log] hears every change.
  const PhotoMarkupDemo({required this.log, super.key});

  /// The gallery's event log.
  final void Function(String) log;

  @override
  State<PhotoMarkupDemo> createState() => _PhotoMarkupDemoState();
}

class _PhotoMarkupDemoState extends State<PhotoMarkupDemo> {
  static const _w = 480, _h = 320;
  late final ui.Image _photo = _draw();
  var _marks = <PhotoMarkupMark>[
    const PhotoMarkupMark(
      tool: PhotoMarkupTool.arrow,
      points: [Offset(0.2, 0.25), Offset(0.45, 0.55)],
      color: Color(0xFFE53935),
    ),
    // A stylus stroke that presses harder toward its middle (#4643).
    const PhotoMarkupMark(
      tool: PhotoMarkupTool.pen,
      points: [
        Offset(0.6, 0.2),
        Offset(0.66, 0.17),
        Offset(0.72, 0.16),
        Offset(0.78, 0.17),
        Offset(0.84, 0.2),
        Offset(0.9, 0.25),
      ],
      pressures: [0.1, 0.45, 0.85, 1, 0.6, 0.15],
      color: Color(0xFF1E88E5),
      width: 0.03,
    ),
    const PhotoMarkupMark(
      tool: PhotoMarkupTool.text,
      points: [Offset(0.05, 0.08)],
      color: Color(0xFFFFFFFF),
      text: 'Our tree\nplanted 2019',
      size: 0.06,
    ),
  ];
  var _undone = <PhotoMarkupMark>[];
  var _tool = PhotoMarkupTool.pen;
  var _color = PhotoMarkupMark.palette.first;
  var _width = PhotoMarkupMark.defaultWidth;
  var _textSize = PhotoMarkupMark.defaultTextSize;

  /// A looping scribble standing in for a saved signature.
  static final _signature = PhotoMarkupSignature(
    strokes: [
      [
        for (var i = 0; i <= 40; i++)
          Offset(
            0.05 + 0.9 * i / 40,
            0.5 + 0.3 * math.sin(i / 40 * 6 * math.pi) * (1 - i / 60),
          ),
      ],
      const [Offset(0.1, 0.85), Offset(0.9, 0.85)],
    ],
  );

  static ui.Image _draw() {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder)
      ..drawRect(
        Rect.fromLTWH(0, 0, _w.toDouble(), _h.toDouble()),
        Paint()..color = const Color(0xFF9DB7C9),
      )
      ..drawRect(
        const Rect.fromLTWH(0, 200, 480, 120),
        Paint()..color = const Color(0xFF5C8A4A),
      )
      ..drawCircle(
        const Offset(250, 190),
        40,
        Paint()..color = const Color(0xFF8B5A2B),
      );
    return recorder.endRecording().toImageSync(_w, _h);
  }

  @override
  void dispose() {
    _photo.dispose();
    super.dispose();
  }

  void _setMarks(List<PhotoMarkupMark> marks, {bool keepRedo = false}) {
    setState(() {
      _marks = marks;
      if (!keepRedo) _undone = [];
    });
  }

  /// Asks what a box says, starting from [initial]: null when canceled.
  Future<String?> _askText(String initial) => showDialog<String>(
    context: context,
    builder: (ctx) => PhotoMarkupTextDialog(
      initialText: initial,
      onSubmit: (text) => Navigator.of(ctx).pop(text),
      onCancel: () => Navigator.of(ctx).pop(),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 640,
      child: Column(
        children: [
          Expanded(
            child: PhotoMarkupCanvas(
              image: _photo,
              marks: _marks,
              tool: _tool,
              color: _color,
              width: _width,
              onMarkDrawn: (points, pressures) {
                widget.log(
                  'PhotoMarkupCanvas.onMarkDrawn ${points.length}'
                  '${pressures == null ? '' : ' with pressure'}',
                );
                _setMarks([
                  ..._marks,
                  PhotoMarkupMark(
                    tool: _tool,
                    points: points,
                    color: _color,
                    width: _width,
                    pressures: pressures,
                  ),
                ]);
              },
              signature: _signature,
              onSignaturePlaced: (box) {
                widget.log('PhotoMarkupCanvas.onSignaturePlaced $box');
                _setMarks([
                  ..._marks,
                  ..._signature.place(
                    box,
                    Size(_w.toDouble(), _h.toDouble()),
                    _color,
                  ),
                ]);
              },
              onMarkErased: (i) {
                widget.log('PhotoMarkupCanvas.onMarkErased $i');
                _setMarks([..._marks]..removeAt(i));
              },
              onTextPlaced: (at) async {
                widget.log('PhotoMarkupCanvas.onTextPlaced $at');
                final text = await _askText('');
                if (!mounted || text == null || text.isEmpty) return;
                _setMarks([
                  ..._marks,
                  PhotoMarkupMark(
                    tool: PhotoMarkupTool.text,
                    points: [at],
                    color: _color,
                    text: text,
                    size: _textSize,
                  ),
                ]);
              },
              onTextTapped: (i) async {
                widget.log('PhotoMarkupCanvas.onTextTapped $i');
                final text = await _askText(_marks[i].text);
                if (!mounted || text == null) return;
                _setMarks(
                  text.isEmpty ? ([..._marks]..removeAt(i)) : [..._marks]
                    ..[i] = _marks[i].copyWith(text: text),
                );
              },
              onTextMoved: (i, at) {
                widget.log('PhotoMarkupCanvas.onTextMoved $i $at');
                _setMarks([..._marks]..[i] = _marks[i].copyWith(points: [at]));
              },
            ),
          ),
          PhotoMarkupControls(
            tool: _tool,
            color: _color,
            width: _width,
            onToolChanged: (t) {
              widget.log('PhotoMarkupControls.onToolChanged $t');
              setState(() => _tool = t);
            },
            onColorChanged: (c) {
              widget.log('PhotoMarkupControls.onColorChanged $c');
              setState(() => _color = c);
            },
            onWidthChanged: (w) => setState(() => _width = w),
            textSize: _textSize,
            onTextSizeChanged: (v) => setState(() => _textSize = v),
            hasSignature: true,
            onDrawSignature: () =>
                widget.log('PhotoMarkupControls.onDrawSignature'),
            onUndo: _marks.isEmpty
                ? null
                : () {
                    widget.log('PhotoMarkupControls.onUndo');
                    _undone = [..._undone, _marks.last];
                    _setMarks(
                      _marks.sublist(0, _marks.length - 1),
                      keepRedo: true,
                    );
                  },
            onRedo: _undone.isEmpty
                ? null
                : () {
                    widget.log('PhotoMarkupControls.onRedo');
                    final mark = _undone.last;
                    _undone = _undone.sublist(0, _undone.length - 1);
                    _setMarks([..._marks, mark], keepRedo: true);
                  },
          ),
        ],
      ),
    );
  }
}
