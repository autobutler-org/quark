// cspell:ignore gcode toolpath
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/gcode_viewer_controller.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The G-code viewer's surface: the disconnected state when the Quark
/// cannot be reached, otherwise a [QuarkGcodeViewer] fed from [controller],
/// with its error sentence written by [Errors] and the file's size as its
/// status line.
class GcodeViewerBody extends StatelessWidget {
  /// The viewer's state; the caller rebuilds this widget when it changes.
  final GcodeViewerController controller;

  const GcodeViewerBody({required this.controller, super.key});

  @override
  Widget build(BuildContext context) {
    final error = controller.error;
    if (error != null && isQuarkUnreachableError(error)) {
      return QuarkDisconnectedView(
        hostAddress: AppSettings.instance.activeHost,
        onRetry: controller.load,
      );
    }
    final size = controller.fileSize;
    return QuarkGcodeViewer(
      toolpath: controller.toolpath,
      isLoading: controller.isLoading,
      loadProgress: controller.progress,
      error: error == null ? null : Errors.message(error, 'load the toolpath'),
      onRetry: controller.load,
      layer: controller.layer,
      onLayerChanged: controller.setLayer,
      showTravels: controller.showTravels,
      onShowTravelsChanged: controller.setShowTravels,
      statusLabel: size == null
          ? 'G-code'
          : 'G-code · ${StorageDevice.formatBytes(size)}',
    );
  }
}
