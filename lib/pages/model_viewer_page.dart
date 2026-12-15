import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/controllers/model_viewer_controller.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/pages/generic_file_viewer_page.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/widgets/layout/embedded_file_pane_scope.dart';
import 'package:quark/widgets/layout/file_route_chrome.dart';
import 'package:quark/widgets/layout/leave_pop_scope.dart';
import 'package:quark/widgets/model_viewer/model_viewer_body.dart';

/// The 3D model viewer at `/model/<path>` (#2988): an STL, OBJ, PLY, glTF or
/// 3MF file drawn to orbit, pan and zoom, with its size, area, volume,
/// counts and print-bed fit.
///
/// A file the viewer will not draw (over the size, triangle or time cap, or
/// not a valid model) falls back to the file's details and download
/// actions, the same page any file without a viewer gets, with a note
/// saying why.
class ModelViewerPage extends StatefulWidget {
  /// The file's files-relative path.
  final String filePath;

  /// The device the file is on, empty for the internal drive.
  final String deviceSerial;

  /// The viewer's state; a test passes one with fake reads.
  final ModelViewerController? controller;

  const ModelViewerPage({
    required this.filePath,
    this.deviceSerial = '',
    this.controller,
    super.key,
  });

  @override
  State<ModelViewerPage> createState() => _ModelViewerPageState();
}

class _ModelViewerPageState extends State<ModelViewerPage> {
  late final ModelViewerController _controller =
      widget.controller ??
      ModelViewerController(
        path: widget.filePath,
        serial: serialOrNull(widget.deviceSerial),
      );

  @override
  void initState() {
    super.initState();
    _controller
      ..addListener(_announceFallback)
      ..load();
  }

  @override
  void dispose() {
    _controller.removeListener(_announceFallback);
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  void _announceFallback() {
    final fallback = _controller.fallback;
    if (fallback == null || !mounted) return;
    showMessage(context, Errors.modelPreview(fallback));
  }

  @override
  Widget build(BuildContext context) {
    final embedded = EmbeddedFilePaneScope.maybeOf(context) != null;
    final canPop = embedded ? false : context.canPop();
    void leave() => context.go(
      AppRoutes.leaveFile(
        context,
        widget.filePath,
        serial: widget.deviceSerial,
      ),
    );

    Widget fallbackViewer() => GenericFileViewerPage(
      node: FileNode(
        name: widget.filePath.split('/').last,
        size: _controller.fileSize ?? 0,
        isDir: false,
        deviceName: '',
        devicePath: '',
        deviceSerial: widget.deviceSerial,
        dirPath: widget.filePath,
      ),
      onClose: embedded ? null : (canPop ? context.pop : leave),
    );

    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) => _controller.fallback != null
          ? embedded
                ? fallbackViewer()
                : LeavePopScope(onLeave: leave, child: fallbackViewer())
          : FileRouteChrome(
              filePath: widget.filePath,
              deviceSerial: widget.deviceSerial,
              body: SafeArea(
                top: false,
                child: ModelViewerBody(controller: _controller),
              ),
            ),
    );
  }
}
