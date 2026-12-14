// cspell:ignore gcode toolpath
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A twisted square cup written out as G-code and read back with
/// `parseQuarkGcode`, so the gallery shows the parser and the viewer
/// together. The demo keeps the layer and the travels flag the viewer
/// leaves to its caller, and logs each change.
class GcodeViewerDemo extends StatefulWidget {
  /// Creates the demo; [log] receives each callback.
  const GcodeViewerDemo({required this.log, super.key});

  /// Writes a line to the gallery's event panel.
  final void Function(String message) log;

  @override
  State<GcodeViewerDemo> createState() => _GcodeViewerDemoState();
}

class _GcodeViewerDemoState extends State<GcodeViewerDemo> {
  static final QuarkGcodeToolpath _cup = parseQuarkGcode(
    Uint8List.fromList(utf8.encode(_cupGcode(40))),
  );

  int _layer = 20;
  bool _showTravels = false;

  /// A 30 mm square cup of [layers] layers, turning a little each layer,
  /// with a solid floor of arcs and a travel between the wall and a corner
  /// tab on each layer.
  static String _cupGcode(int layers) {
    final gcode = StringBuffer('G21\nG90\nM82\nG92 E0\n');
    var e = 0.0;
    for (var layer = 0; layer < layers; layer++) {
      final z = 0.2 * (layer + 1);
      final turn = layer * math.pi / 180;
      gcode.writeln('G1 Z${z.toStringAsFixed(2)}');
      final corners = [
        for (var c = 0; c < 4; c++)
          (
            50 +
                15 *
                    math.sqrt2 *
                    math.cos(turn + math.pi / 4 + c * math.pi / 2),
            50 +
                15 *
                    math.sqrt2 *
                    math.sin(turn + math.pi / 4 + c * math.pi / 2),
          ),
      ];
      final start = corners.last;
      gcode.writeln(
        'G0 X${start.$1.toStringAsFixed(3)} Y${start.$2.toStringAsFixed(3)}',
      );
      for (final corner in corners) {
        e += 1;
        gcode.writeln(
          'G1 X${corner.$1.toStringAsFixed(3)} '
          'Y${corner.$2.toStringAsFixed(3)} E${e.toStringAsFixed(3)}',
        );
      }
      if (layer < 3) {
        // A floor of rings, each a full circle drawn as one G2.
        for (var r = 12.0; r > 1; r -= 2) {
          gcode.writeln('G0 X${(50 + r).toStringAsFixed(3)} Y50');
          e += 1;
          gcode.writeln(
            'G2 X${(50 + r).toStringAsFixed(3)} Y50 I${(-r).toStringAsFixed(3)} '
            'J0 E${e.toStringAsFixed(3)}',
          );
        }
      }
      gcode.writeln('G0 X20 Y20');
      e += 0.5;
      gcode.writeln('G1 X26 Y20 E${e.toStringAsFixed(3)}');
    }
    return gcode.toString();
  }

  @override
  Widget build(BuildContext context) => QuarkGcodeViewer(
    toolpath: _cup,
    layer: _layer,
    onLayerChanged: (layer) {
      widget.log('QuarkGcodeViewer.onLayerChanged($layer)');
      setState(() => _layer = layer);
    },
    showTravels: _showTravels,
    onShowTravelsChanged: (show) {
      widget.log('QuarkGcodeViewer.onShowTravelsChanged($show)');
      setState(() => _showTravels = show);
    },
    statusLabel: 'GCODE · demo cup',
  );
}
