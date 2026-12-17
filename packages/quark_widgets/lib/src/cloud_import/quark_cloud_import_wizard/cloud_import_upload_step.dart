import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_dropdown_field.dart';
import '../../core/quark_loader.dart';
import '../../models/cloud_import_file.dart';
import '../../models/cloud_import_provider.dart';
import '../../models/upload_target.dart';
import '../../theme/quark_tokens.dart';
import 'cloud_import_queued_file_row.dart';

/// Step 3 of `QuarkCloudImportWizard`: destination drive and dated folder name,
/// `.zip` file picker and drop zone, queued file list, and upfront cleanup
/// disclosure before **Start import** (#904).
class CloudImportUploadStep extends StatefulWidget {
  /// Creates step 3.
  const CloudImportUploadStep({
    required this.provider,
    required this.drives,
    required this.drivesLoading,
    required this.selectedDriveSerial,
    required this.targetFolderName,
    required this.files,
    required this.onSelectDrive,
    required this.onTargetFolderChanged,
    required this.onPickFiles,
    required this.onRemoveFile,
    required this.onBack,
    required this.onStartImport,
    this.drivesError,
    this.onRetryDrives,
    this.fileWarning,
    this.validationError,
    this.dropZoneWrapper,
    super.key,
  });

  /// Selected cloud provider.
  final CloudImportProvider provider;

  /// Storage drives the user can import to.
  final List<UploadTarget> drives;

  /// Whether storage drives are still loading.
  final bool drivesLoading;

  /// Error text when loading drives failed, or null.
  final String? drivesError;

  /// Called when the user retries loading drives.
  final VoidCallback? onRetryDrives;

  /// Currently selected destination drive serial (`''` for internal), or null.
  final String? selectedDriveSerial;

  /// Destination folder name under the user's home folder.
  final String targetFolderName;

  /// Queued `.zip` archives ready for upload.
  final List<CloudImportFile> files;

  /// Non-blocking warning shown near the drop zone (for example, skipped
  /// non-zip files).
  final String? fileWarning;

  /// Inline validation error for the folder name or start action, or null.
  final String? validationError;

  /// Called when the user selects another destination drive.
  final ValueChanged<String> onSelectDrive;

  /// Called when the user edits the destination folder name.
  final ValueChanged<String> onTargetFolderChanged;

  /// Called when the user taps **Choose .zip files**.
  final VoidCallback onPickFiles;

  /// Called with [CloudImportFile.id] when the user removes a queued file.
  final ValueChanged<String> onRemoveFile;

  /// Called when the user taps **Back**.
  final VoidCallback onBack;

  /// Called when the user taps **Start import**.
  final VoidCallback onStartImport;

  /// Optional wrapper supplied by the app to attach desktop/web drag-and-drop
  /// around the drop zone container.
  final Widget Function(Widget child)? dropZoneWrapper;

  @override
  State<CloudImportUploadStep> createState() => _CloudImportUploadStepState();
}

class _CloudImportUploadStepState extends State<CloudImportUploadStep> {
  late final TextEditingController _folderController;

  @override
  void initState() {
    super.initState();
    _folderController = TextEditingController(text: widget.targetFolderName);
  }

  @override
  void didUpdateWidget(covariant CloudImportUploadStep oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.targetFolderName != _folderController.text) {
      _folderController.value = TextEditingValue(
        text: widget.targetFolderName,
        selection: TextSelection.collapsed(
          offset: widget.targetFolderName.length,
        ),
      );
    }
  }

  @override
  void dispose() {
    _folderController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final enabledDrives = [
      for (final drive in widget.drives)
        if (drive.unavailableReason == null) drive,
    ];
    final hasKnownSizes = widget.files.any((f) => f.sizeBytes != null);
    final totalBytes = widget.files.fold<int>(
      0,
      (sum, f) => sum + (f.sizeBytes ?? 0),
    );
    final canStart =
        widget.files.isNotEmpty &&
        widget.targetFolderName.trim().isNotEmpty &&
        !widget.drivesLoading &&
        (enabledDrives.isEmpty || widget.selectedDriveSerial != null);

    final dropContent = Container(
      key: const ValueKey('cloud_import_drop_zone'),
      padding: EdgeInsets.all(tokens.spacingLg),
      decoration: BoxDecoration(
        color: tokens.sidebar,
        borderRadius: BorderRadius.circular(tokens.radiusLg),
        border: Border.all(color: tokens.outline),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(
            QuarkIcons.upload_rounded,
            size: 32,
            color: tokens.secondaryForeground,
          ),
          SizedBox(height: tokens.spacingSm),
          Text(
            'Drop your .zip archives here',
            textAlign: TextAlign.center,
            style: theme.textTheme.titleSmall?.copyWith(
              color: tokens.foreground,
              fontWeight: FontWeight.w600,
            ),
          ),
          SizedBox(height: tokens.spacingXs),
          Text(
            'You can select multiple .zip files at once.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: tokens.secondaryForeground,
            ),
          ),
          SizedBox(height: tokens.spacingMd),
          OutlinedButton.icon(
            key: const ValueKey('cloud_import_pick_files'),
            onPressed: widget.onPickFiles,
            icon: const Icon(QuarkIcons.folder_open, size: 18),
            label: const Text('Choose .zip files'),
          ),
        ],
      ),
    );

    final wrappedDropZone = widget.dropZoneWrapper == null
        ? dropContent
        : widget.dropZoneWrapper!(dropContent);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Upload & import',
          style: theme.textTheme.headlineSmall?.copyWith(
            color: tokens.foreground,
            fontWeight: FontWeight.w600,
          ),
        ),
        SizedBox(height: tokens.spacingXs),
        Text(
          'Choose where your ${widget.provider.title} data will land on your '
          'Quark, then add your downloaded .zip archives.',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: tokens.secondaryForeground,
          ),
        ),
        SizedBox(height: tokens.spacingLg),
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: EdgeInsets.all(tokens.spacingMd),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Destination drive',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: tokens.secondaryForeground,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                SizedBox(height: tokens.spacingSm),
                if (widget.drivesLoading)
                  Row(
                    children: [
                      const QuarkLoader(size: 20),
                      SizedBox(width: tokens.spacingSm),
                      Text(
                        'Loading storage drives…',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: tokens.secondaryForeground,
                        ),
                      ),
                    ],
                  )
                else if (widget.drivesError != null)
                  Wrap(
                    spacing: tokens.spacingSm,
                    runSpacing: tokens.spacingSm,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        widget.drivesError!,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: tokens.error,
                        ),
                      ),
                      if (widget.onRetryDrives != null)
                        TextButton(
                          key: const ValueKey('cloud_import_retry_drives'),
                          onPressed: widget.onRetryDrives,
                          child: const Text('Try again'),
                        ),
                    ],
                  )
                else if (enabledDrives.isNotEmpty)
                  QuarkDropdownField<String>(
                    key: ValueKey(
                      'cloud_import_drive_picker_${widget.selectedDriveSerial ?? ''}',
                    ),
                    initialValue:
                        enabledDrives.any(
                          (d) => d.serial == widget.selectedDriveSerial,
                        )
                        ? widget.selectedDriveSerial
                        : enabledDrives.first.serial,
                    items: [
                      for (final drive in enabledDrives)
                        DropdownMenuItem<String>(
                          value: drive.serial,
                          child: Text(
                            [
                              drive.name.isNotEmpty
                                  ? drive.name
                                  : (drive.isInternal
                                        ? 'Internal storage'
                                        : 'Storage drive'),
                              if (drive.isInternal) 'Internal',
                              if (drive.isDefault) 'Default',
                            ].join(' · '),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (serial) {
                      if (serial != null) widget.onSelectDrive(serial);
                    },
                  )
                else
                  Text(
                    'Internal storage',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: tokens.cardForeground,
                    ),
                  ),
                SizedBox(height: tokens.spacingMd),
                Text(
                  'Destination folder',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: tokens.secondaryForeground,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                SizedBox(height: tokens.spacingSm),
                TextField(
                  key: const ValueKey('cloud_import_folder_field'),
                  controller: _folderController,
                  onChanged: widget.onTargetFolderChanged,
                  decoration: InputDecoration(
                    hintText: widget.provider.defaultFolderPrefix,
                    prefixIcon: const Icon(QuarkIcons.folder, size: 20),
                    errorText: widget.validationError,
                  ),
                ),
              ],
            ),
          ),
        ),
        SizedBox(height: tokens.spacingMd),
        wrappedDropZone,
        if (widget.fileWarning != null) ...[
          SizedBox(height: tokens.spacingSm),
          Text(
            widget.fileWarning!,
            key: const ValueKey('cloud_import_file_warning'),
            style: theme.textTheme.bodySmall?.copyWith(color: tokens.warning),
          ),
        ],
        if (widget.files.isNotEmpty) ...[
          SizedBox(height: tokens.spacingMd),
          Card(
            key: const ValueKey('cloud_import_file_list'),
            margin: EdgeInsets.zero,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    tokens.spacingMd,
                    tokens.spacingSm,
                    tokens.spacingMd,
                    tokens.spacingXs,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          widget.files.length == 1
                              ? '1 archive queued'
                              : '${widget.files.length} archives queued',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: tokens.secondaryForeground,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (hasKnownSizes)
                        Text(
                          formatCloudImportBytes(totalBytes),
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: tokens.mutedForeground,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                for (var i = 0; i < widget.files.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  CloudImportQueuedFileRow(
                    file: widget.files[i],
                    onRemove: () => widget.onRemoveFile(widget.files[i].id),
                  ),
                ],
              ],
            ),
          ),
        ],
        SizedBox(height: tokens.spacingMd),
        Container(
          key: const ValueKey('cloud_import_disclosure'),
          padding: EdgeInsets.all(tokens.spacingMd),
          decoration: BoxDecoration(
            color: tokens.primary.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(tokens.radiusMd),
            border: Border.all(color: tokens.border),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(QuarkIcons.info_outline, size: 20, color: tokens.primary),
              SizedBox(width: tokens.spacingSm),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'How Quark handles this import',
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: tokens.foreground,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    SizedBox(height: tokens.spacingXs),
                    Text(
                      widget.provider.cleanupDisclosure,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: tokens.secondaryForeground,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        SizedBox(height: tokens.spacingLg),
        Wrap(
          spacing: tokens.spacingSm,
          runSpacing: tokens.spacingSm,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton(
              key: const ValueKey('cloud_import_back'),
              onPressed: widget.onBack,
              child: const Text('Back'),
            ),
            FilledButton(
              key: const ValueKey('cloud_import_start'),
              onPressed: canStart ? widget.onStartImport : null,
              child: const Text('Start import'),
            ),
          ],
        ),
      ],
    );
  }
}
