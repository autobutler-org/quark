// cspell:ignore gcode toolpath
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/gcode_viewer_controller.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/widgets/gcode_viewer/gcode_viewer_body.dart';
import 'package:quark/widgets/layout/file_route_chrome.dart';

/// The G-code toolpath viewer at `/gcode/<path>` (#3229): a slicer's print
/// file seen from above one layer at a time, with a layer scrubber. The
/// file is read in ranged chunks, so a large one shows its progress and,
/// past the caps, its lower layers.
class GcodeViewerPage extends StatefulWidget {
  /// The file's files-relative path.
  final String filePath;

  /// The device the file is on, empty for the internal drive.
  final String deviceSerial;

  /// The viewer's state; a test passes one with fake reads.
  final GcodeViewerController? controller;

  const GcodeViewerPage({
    required this.filePath,
    this.deviceSerial = '',
    this.controller,
    super.key,
  });

  @override
  State<GcodeViewerPage> createState() => _GcodeViewerPageState();
}

class _GcodeViewerPageState extends State<GcodeViewerPage> {
  late final GcodeViewerController _controller =
      widget.controller ??
      GcodeViewerController(
        path: widget.filePath,
        serial: serialOrNull(widget.deviceSerial),
      );

  @override
  void initState() {
    super.initState();
    _controller.load();
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FileRouteChrome(
    filePath: widget.filePath,
    deviceSerial: widget.deviceSerial,
    body: SafeArea(
      top: false,
      child: ListenableBuilder(
        listenable: _controller,
        builder: (context, _) => GcodeViewerBody(controller: _controller),
      ),
    ),
  );
}
