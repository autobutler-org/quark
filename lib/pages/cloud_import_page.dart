import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/cloud_import_controller.dart';
import 'package:quark/router.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark/widgets/upload_drop_zone.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:url_launcher/url_launcher.dart';

/// Guided cloud provider data import page (`/settings/import`, #904).
///
/// Reached from Settings -> General and Settings -> Account -> Account and
/// data. Composes [QuarkCloudImportWizard] over [CloudImportController] and
/// wires external export links, drag-and-drop, and completion navigation.
///
/// Keys: `cloud_import_page` plus all `cloud_import_*` keys emitted by
/// [QuarkCloudImportWizard].
class CloudImportPage extends StatefulWidget {
  /// Creates the cloud import page. [controller] and [onLaunchUrl] are
  /// injectable for tests.
  const CloudImportPage({this.controller, this.onLaunchUrl, super.key});

  /// Optional controller override for deterministic widget tests.
  final CloudImportController? controller;

  /// Optional external URL launcher override for tests.
  final Future<void> Function(String url)? onLaunchUrl;

  @override
  State<CloudImportPage> createState() => _CloudImportPageState();
}

class _CloudImportPageState extends State<CloudImportPage> {
  late final CloudImportController _controller;
  late final bool _ownsController;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? CloudImportController();
  }

  @override
  void dispose() {
    if (_ownsController) {
      _controller.dispose();
    }
    super.dispose();
  }

  Future<void> _openExportUrl(String url) async {
    final override = widget.onLaunchUrl;
    if (override != null) {
      await override(url);
      return;
    }
    await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  void _openInPhotos() => context.go(AppRoutes.photos);

  void _openInFiles() {
    final folder = _controller.progress.destinationFolder ?? '';
    final serial = _controller.selectedDriveSerial ?? '';
    context.go(AppRoutes.filesPath(folder, serial: serial));
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Scaffold(
      key: const ValueKey('cloud_import_page'),
      appBar: ChromeAppBar(title: const Text('Import from cloud provider')),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: _controller,
          builder: (context, _) => UploadDropZone(
            enabled: _controller.step == CloudImportStep.upload,
            onDrop: _controller.addDroppedItems,
            child: SingleChildScrollView(
              padding: EdgeInsets.all(tokens.spacingMd),
              child: QuarkCloudImportWizard(
                step: _controller.step,
                selectedProviderId: _controller.selectedProviderId,
                drives: _controller.drives,
                drivesLoading: _controller.drivesLoading,
                drivesError: _controller.drivesError,
                onRetryDrives: _controller.loadDrives,
                selectedDriveSerial: _controller.selectedDriveSerial,
                targetFolderName: _controller.targetFolderName,
                files: _controller.files,
                fileWarning: _controller.fileWarning,
                validationError: _controller.validationError,
                progress: _controller.progress,
                onSelectProvider: _controller.selectProvider,
                onNextStep: _controller.nextStep,
                onPreviousStep: _controller.previousStep,
                onOpenExportUrl: _openExportUrl,
                onSelectDrive: _controller.selectDrive,
                onTargetFolderChanged: _controller.setTargetFolderName,
                onPickFiles: _controller.pickFiles,
                onRemoveFile: _controller.removeFile,
                onStartImport: _controller.startImport,
                onCancelImport: _controller.cancelImport,
                onRetryImport: _controller.startImport,
                onBackToFiles: _controller.previousStep,
                onOpenPhotos: _openInPhotos,
                onOpenFiles: _openInFiles,
                onImportMore: _controller.resetForMore,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
