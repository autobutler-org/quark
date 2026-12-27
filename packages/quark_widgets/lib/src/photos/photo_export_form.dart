import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/photo_export_settings.dart';
import '../theme/quark_tokens.dart';
import 'photo_export_form/photo_export_choices.dart';
import 'photo_export_form/photo_export_section.dart';

/// The choices of a photo export (#4209): size, format, quality, metadata and
/// where the new file goes, with Cancel and Export under them.
///
/// The form holds no choice of its own: [settings] comes in and every change
/// goes out through [onChanged]. The size is the photo's own or a long edge
/// of 4096, 2048 or 1024 px, or one typed in; an export never upscales. A
/// format in [unavailableFormats] is shown but cannot be picked, its reason
/// as the chip's tooltip and once in a line under the row. Quality shows only
/// for a lossy format. "Choose a folder…" calls [onChooseFolder], and reads
/// as [folderName] once one is chosen. Download is offered only when
/// [allowDownload].
///
/// Key prefixes: `photo_export_size_<original|4096|2048|1024|custom>`,
/// `photo_export_custom_size` on the long-edge field,
/// `photo_export_format_<jpeg|png|webp|avif|heic>`, `photo_export_quality`
/// on the slider, `photo_export_metadata_<keep|remove-location|remove-location-camera>`,
/// `photo_export_where_<beside|folder|download>`,
/// `photo_export_cancel` and `photo_export_submit`.
///
/// ```dart
/// PhotoExportForm(
///   settings: controller.settings,
///   photoCount: 1,
///   unavailableFormats: const {
///     PhotoExportFormat.webp: "The Quark can't save this format yet.",
///   },
///   folderName: controller.folderName,
///   onChanged: controller.update,
///   onChooseFolder: chooseFolder,
///   onExport: controller.export,
///   onCancel: () => Navigator.of(context).pop(),
/// );
/// ```
class PhotoExportForm extends StatefulWidget {
  /// Creates the form over [settings].
  const PhotoExportForm({
    required this.settings,
    required this.onChanged,
    required this.onChooseFolder,
    required this.onExport,
    required this.onCancel,
    this.photoCount = 1,
    this.unavailableFormats = const {},
    this.folderName,
    this.allowDownload = true,
    this.isExporting = false,
    this.error,
    super.key,
  });

  /// The choices made so far.
  final PhotoExportSettings settings;

  /// Called with the settings after any change.
  final ValueChanged<PhotoExportSettings> onChanged;

  /// Opens a folder picker. The caller sets the destination to
  /// [PhotoExportDestination.folder] once a folder is picked.
  final VoidCallback onChooseFolder;

  /// Starts the export. Not called while [isExporting], or while the
  /// settings cannot be exported.
  final VoidCallback onExport;

  /// Closes the form without exporting.
  final VoidCallback onCancel;

  /// How many photos are being exported, for the Export button's words.
  final int photoCount;

  /// The formats the Quark cannot save, each with a one-line reason.
  final Map<PhotoExportFormat, String> unavailableFormats;

  /// The name of the folder chosen, or null before one is.
  final String? folderName;

  /// Whether "Download to this device" is offered.
  final bool allowDownload;

  /// Whether an export is under way, which disables Export and shows a
  /// loader on it.
  final bool isExporting;

  /// Why the last export failed, or null.
  final String? error;

  @override
  State<PhotoExportForm> createState() => _PhotoExportFormState();
}

class _PhotoExportFormState extends State<PhotoExportForm> {
  late final TextEditingController _customSize = TextEditingController(
    text: widget.settings.customSize && widget.settings.longEdge > 0
        ? '${widget.settings.longEdge}'
        : '',
  );

  @override
  void dispose() {
    _customSize.dispose();
    super.dispose();
  }

  PhotoExportSettings get _settings => widget.settings;

  void _pickSize(int? longEdge) {
    if (longEdge != null) {
      widget.onChanged(
        _settings.copyWith(longEdge: longEdge, customSize: false),
      );
      return;
    }
    widget.onChanged(
      _settings.copyWith(
        longEdge: int.tryParse(_customSize.text) ?? 0,
        customSize: true,
      ),
    );
  }

  void _pickDestination(PhotoExportDestination destination) {
    if (destination == PhotoExportDestination.folder) {
      widget.onChooseFolder();
      return;
    }
    widget.onChanged(_settings.copyWith(destination: destination));
  }

  bool get _canExport =>
      !widget.isExporting &&
      !widget.unavailableFormats.containsKey(_settings.format) &&
      (!_settings.customSize || _settings.longEdge > 0) &&
      _settings.hasValidSize &&
      (_settings.destination != PhotoExportDestination.folder ||
          widget.folderName != null);

  /// The unavailable formats grouped by reason: "WebP, AVIF and HEIC: why".
  String? get _formatNote {
    final byReason = <String, List<String>>{};
    for (final MapEntry(key: format, value: reason)
        in widget.unavailableFormats.entries) {
      (byReason[reason] ??= []).add(format.label);
    }
    if (byReason.isEmpty) return null;
    String names(List<String> labels) => labels.length == 1
        ? labels.single
        : '${labels.sublist(0, labels.length - 1).join(', ')} and '
              '${labels.last}';
    return [
      for (final MapEntry(key: reason, value: labels) in byReason.entries)
        '${names(labels)}: $reason',
    ].join('\n');
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final settings = _settings;
    final error = widget.error;
    final folderName = widget.folderName;
    final sizeValue = settings.customSize ? null : settings.longEdge;
    final customSize = settings.customSize;
    final count = widget.photoCount;
    final sizeTooLarge =
        customSize && settings.longEdge > PhotoExportSettings.maxLongEdge;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacingLg,
      children: [
        PhotoExportSection(
          title: 'Size',
          note: 'A photo is never made larger than it is.',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: tokens.spacingSm,
            children: [
              PhotoExportChoices<int?>(
                choices: [
                  const PhotoExportChoice(
                    value: 0,
                    label: 'Original',
                    keyName: 'photo_export_size_original',
                  ),
                  for (final edge in PhotoExportSettings.presetLongEdges)
                    PhotoExportChoice(
                      value: edge,
                      label: '$edge px',
                      keyName: 'photo_export_size_$edge',
                    ),
                  const PhotoExportChoice(
                    value: null,
                    label: 'Custom',
                    keyName: 'photo_export_size_custom',
                  ),
                ],
                selected: sizeValue,
                onSelected: _pickSize,
              ),
              if (customSize)
                TextField(
                  key: const ValueKey('photo_export_custom_size'),
                  controller: _customSize,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: InputDecoration(
                    labelText: 'Long edge in pixels',
                    errorText: sizeTooLarge
                        ? 'At most ${PhotoExportSettings.maxLongEdge} px'
                        : settings.longEdge > 0 &&
                              settings.longEdge <
                                  PhotoExportSettings.minLongEdge
                        ? 'At least ${PhotoExportSettings.minLongEdge} px'
                        : null,
                  ),
                  onChanged: (text) => widget.onChanged(
                    settings.copyWith(longEdge: int.tryParse(text) ?? 0),
                  ),
                ),
            ],
          ),
        ),
        PhotoExportSection(
          title: 'Format',
          note: _formatNote,
          child: PhotoExportChoices<PhotoExportFormat>(
            choices: [
              for (final format in PhotoExportFormat.values)
                PhotoExportChoice(
                  value: format,
                  label: format.label,
                  keyName: 'photo_export_format_${format.wire}',
                  disabledReason: widget.unavailableFormats[format],
                ),
            ],
            selected: settings.format,
            onSelected: (format) =>
                widget.onChanged(settings.copyWith(format: format)),
          ),
        ),
        if (settings.format.isLossy)
          PhotoExportSection(
            title: 'Quality: ${settings.quality}',
            child: Slider(
              key: const ValueKey('photo_export_quality'),
              value: settings.quality.toDouble(),
              min: 1,
              max: 100,
              divisions: 99,
              label: '${settings.quality}',
              semanticFormatterCallback: (value) => 'Quality ${value.round()}',
              onChanged: (value) =>
                  widget.onChanged(settings.copyWith(quality: value.round())),
            ),
          ),
        PhotoExportSection(
          title: 'Metadata',
          note:
              'Camera details are the make, model, lens and serial number. '
              'The photo is turned upright either way.',
          child: PhotoExportChoices<PhotoExportMetadata>(
            choices: [
              for (final metadata in PhotoExportMetadata.values)
                PhotoExportChoice(
                  value: metadata,
                  label: metadata.label,
                  keyName: 'photo_export_metadata_${metadata.wire}',
                ),
            ],
            selected: settings.metadata,
            onSelected: (metadata) =>
                widget.onChanged(settings.copyWith(metadata: metadata)),
          ),
        ),
        PhotoExportSection(
          title: 'Where',
          child: PhotoExportChoices<PhotoExportDestination>(
            choices: [
              PhotoExportChoice(
                value: PhotoExportDestination.beside,
                label: count == 1
                    ? 'Beside the original'
                    : 'Beside the originals',
                keyName: 'photo_export_where_beside',
              ),
              PhotoExportChoice(
                value: PhotoExportDestination.folder,
                label: folderName ?? 'Choose a folder…',
                keyName: 'photo_export_where_folder',
              ),
              if (widget.allowDownload)
                const PhotoExportChoice(
                  value: PhotoExportDestination.download,
                  label: 'Download to this device',
                  keyName: 'photo_export_where_download',
                ),
            ],
            selected: settings.destination,
            onSelected: _pickDestination,
          ),
        ),
        if (error != null)
          Text(
            error,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          spacing: tokens.spacingSm,
          children: [
            TextButton(
              key: const ValueKey('photo_export_cancel'),
              onPressed: widget.onCancel,
              child: const Text('Cancel'),
            ),
            Flexible(
              child: FilledButton(
                key: const ValueKey('photo_export_submit'),
                onPressed: _canExport ? widget.onExport : null,
                child: widget.isExporting
                    ? const QuarkLoader(size: 20)
                    : Text(
                        count == 1 ? 'Export' : 'Export $count photos',
                        overflow: TextOverflow.ellipsis,
                      ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
