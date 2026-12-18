import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Interactive demo for [QuarkCloudImportWizard] in the widget gallery (#904).
class CloudImportWizardDemo extends StatefulWidget {
  /// Creates the demo, forwarding every user interaction to [log].
  const CloudImportWizardDemo({required this.log, super.key});

  /// Event sink provided by the widget gallery.
  final void Function(String event) log;

  @override
  State<CloudImportWizardDemo> createState() => _CloudImportWizardDemoState();
}

class _CloudImportWizardDemoState extends State<CloudImportWizardDemo> {
  static const _drives = [
    UploadTarget(
      serial: '',
      name: 'Internal storage',
      isInternal: true,
      isDefault: true,
    ),
    UploadTarget(
      serial: 'USB-BACKUP-01',
      name: 'Passport 2TB',
      mountPoint: '/mnt/passport',
    ),
  ];

  CloudImportStep _step = CloudImportStep.chooseProvider;
  CloudImportProviderId _providerId = CloudImportProviderId.googleTakeout;
  String _selectedDrive = '';
  String _folderName = 'Google Takeout 2026-12-17';
  List<CloudImportFile> _files = const [
    CloudImportFile(
      id: 'f1',
      name: 'takeout-20261217T100000Z-001.zip',
      sizeBytes: 2147483648,
    ),
    CloudImportFile(
      id: 'f2',
      name: 'takeout-20261217T100000Z-002.zip',
      sizeBytes: 1288490188,
    ),
  ];
  CloudImportProgress _progress = const CloudImportProgress();

  void _selectProvider(CloudImportProviderId id) {
    final provider = CloudImportProvider.byId(id);
    setState(() {
      _providerId = id;
      _folderName = '${provider.defaultFolderPrefix} 2026-12-17';
    });
    widget.log('QuarkCloudImportWizard.onSelectProvider(${id.name})');
  }

  void _nextStep() {
    setState(() {
      _step = switch (_step) {
        CloudImportStep.chooseProvider => CloudImportStep.instructions,
        CloudImportStep.instructions => CloudImportStep.upload,
        CloudImportStep.upload => CloudImportStep.progress,
        CloudImportStep.progress => CloudImportStep.progress,
      };
    });
    widget.log('QuarkCloudImportWizard.onNextStep -> ${_step.name}');
  }

  void _previousStep() {
    setState(() {
      _step = switch (_step) {
        CloudImportStep.chooseProvider => CloudImportStep.chooseProvider,
        CloudImportStep.instructions => CloudImportStep.chooseProvider,
        CloudImportStep.upload => CloudImportStep.instructions,
        CloudImportStep.progress => CloudImportStep.upload,
      };
    });
    widget.log('QuarkCloudImportWizard.onPreviousStep -> ${_step.name}');
  }

  void _startImport() {
    setState(() {
      _step = CloudImportStep.progress;
      _progress = CloudImportProgress(
        phase: CloudImportPhase.completed,
        statusLabel: 'Import complete',
        usedTakeoutImporter: _providerId == CloudImportProviderId.googleTakeout,
        destinationFolder: '$_folderName/Google Photos',
        importedArchiveCount: _files.length,
        fraction: 1,
      );
    });
    widget.log('QuarkCloudImportWizard.onStartImport');
  }

  @override
  Widget build(BuildContext context) {
    return QuarkCloudImportWizard(
      step: _step,
      selectedProviderId: _providerId,
      drives: _drives,
      selectedDriveSerial: _selectedDrive,
      targetFolderName: _folderName,
      files: _files,
      progress: _progress,
      onSelectProvider: _selectProvider,
      onNextStep: _nextStep,
      onPreviousStep: _previousStep,
      onOpenExportUrl: (url) =>
          widget.log('QuarkCloudImportWizard.onOpenExportUrl($url)'),
      onSelectDrive: (serial) {
        setState(() => _selectedDrive = serial);
        widget.log('QuarkCloudImportWizard.onSelectDrive($serial)');
      },
      onTargetFolderChanged: (name) {
        setState(() => _folderName = name);
        widget.log('QuarkCloudImportWizard.onTargetFolderChanged($name)');
      },
      onPickFiles: () {
        setState(() {
          final next = _files.length + 1;
          _files = [
            ..._files,
            CloudImportFile(
              id: 'f$next',
              name: 'export-part-$next.zip',
              sizeBytes: 512 * 1024 * 1024,
            ),
          ];
        });
        widget.log('QuarkCloudImportWizard.onPickFiles');
      },
      onRemoveFile: (id) {
        setState(() => _files = _files.where((f) => f.id != id).toList());
        widget.log('QuarkCloudImportWizard.onRemoveFile($id)');
      },
      onStartImport: _startImport,
      onCancelImport: () => widget.log('QuarkCloudImportWizard.onCancelImport'),
      onRetryImport: _startImport,
      onBackToFiles: _previousStep,
      onOpenPhotos: () => widget.log('QuarkCloudImportWizard.onOpenPhotos'),
      onOpenFiles: () => widget.log('QuarkCloudImportWizard.onOpenFiles'),
      onImportMore: () {
        setState(() {
          _step = CloudImportStep.chooseProvider;
          _progress = const CloudImportProgress();
        });
        widget.log('QuarkCloudImportWizard.onImportMore');
      },
    );
  }
}
