import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/document_properties_mixin.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/services/previews_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/document_properties_files.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/utils/file_viewer_actions.dart';
import 'package:quark/widgets/layout/file_viewer_chrome.dart';
import 'package:quark/widgets/sharing/share_file_button.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The fallback viewer for a file Quark has no dedicated viewer for: its
/// details (including embedded document properties for office formats supported
/// by `GET /api/v1/previews/properties`, #3275), with download and
/// open-with-another-app actions.
class GenericFileViewerPage extends StatefulWidget {
  final FileNode node;

  /// Closes the viewer from its back button. Null leaves the app bar's own,
  /// which pops the route this viewer was pushed on.
  final VoidCallback? onClose;

  /// Loads embedded document properties for supported office files; a test
  /// passes a fake.
  final LoadDocumentPropertiesFn loadProperties;

  const GenericFileViewerPage({
    super.key,
    required this.node,
    this.onClose,
    this.loadProperties = PreviewsService.properties,
  });

  @override
  State<GenericFileViewerPage> createState() => _GenericFileViewerPageState();
}

class _GenericFileViewerPageState extends State<GenericFileViewerPage> {
  bool _downloading = false;
  bool _opening = false;
  DocumentProperties? _properties;
  bool _isLoadingProperties = false;
  Object? _propertiesError;
  int _propertiesGeneration = 0;

  bool get _hasOfficeProperties => supportsDocumentProperties(widget.node.name);

  String get _typeLabel {
    final extension = fileExtension(widget.node.name);
    // `report.` has a dot and no extension.
    if (extension.length < 2) return 'Unknown file';
    return '${extension.substring(1).toUpperCase()} file';
  }

  String? get _serial =>
      widget.node.deviceSerial.isEmpty ? null : widget.node.deviceSerial;

  @override
  void initState() {
    super.initState();
    if (_hasOfficeProperties) _loadProperties();
  }

  @override
  void didUpdateWidget(covariant GenericFileViewerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.node.apiPath != widget.node.apiPath ||
        oldWidget.node.deviceSerial != widget.node.deviceSerial ||
        oldWidget.node.name != widget.node.name) {
      _propertiesGeneration++;
      _properties = null;
      _propertiesError = null;
      _isLoadingProperties = false;
      if (_hasOfficeProperties) _loadProperties();
    }
  }

  @override
  void dispose() {
    _propertiesGeneration++;
    super.dispose();
  }

  Future<void> _loadProperties() async {
    final generation = ++_propertiesGeneration;
    setState(() {
      _isLoadingProperties = true;
      _propertiesError = null;
    });
    try {
      final loaded = await widget.loadProperties(
        widget.node.apiPath,
        serial: _serial,
      );
      if (!mounted || generation != _propertiesGeneration) return;
      setState(() {
        _properties = loaded;
        _isLoadingProperties = false;
      });
    } catch (e) {
      if (!mounted || generation != _propertiesGeneration) return;
      setState(() {
        _propertiesError = e;
        _isLoadingProperties = false;
      });
    }
  }

  Future<void> _handleDownload() async {
    setState(() => _downloading = true);
    await downloadViewedFile(
      context,
      path: widget.node.apiPath,
      serial: _serial,
      name: widget.node.name,
    );
    if (mounted) setState(() => _downloading = false);
  }

  Future<void> _handleOpenWith() async {
    setState(() => _opening = true);
    await openViewedFileWithSystem(
      context,
      path: widget.node.apiPath,
      serial: _serial,
      name: widget.node.name,
    );
    if (mounted) setState(() => _opening = false);
  }

  bool get _showPropertiesSection =>
      _hasOfficeProperties &&
      (_isLoadingProperties ||
          _propertiesError != null ||
          (_properties != null && !_properties!.isEmpty));

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);

    return FileViewerChrome(
      name: widget.node.name,
      onClose: widget.onClose,
      hasDownloadAction: true,
      body: Center(
        child: SingleChildScrollView(
          padding: EdgeInsets.all(tokens.spacingXl),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                QuarkFileIcon(
                  kind: fileIconKindForName(
                    widget.node.name,
                    isDir: widget.node.isDir,
                  ),
                  size: 80,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(height: 24),
                Text(
                  widget.node.name,
                  style: theme.textTheme.titleLarge,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(
                  widget.node.size > 0
                      ? '$_typeLabel  ·  ${StorageDevice.formatBytes(widget.node.size)}'
                      : _typeLabel,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 32),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    FilledButton.icon(
                      onPressed: _downloading ? null : _handleDownload,
                      icon: _downloading
                          ? const QuarkLoader(size: 18)
                          : const Icon(QuarkIcons.download_outlined),
                      label: const Text('Download'),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('generic_file_viewer_share'),
                      onPressed: () => shareOpenFile(
                        context,
                        path: widget.node.apiPath,
                        deviceSerial: widget.node.deviceSerial,
                      ),
                      icon: const Icon(QuarkIcons.share_outlined),
                      label: const Text('Share…'),
                    ),
                    if (!kIsWeb)
                      OutlinedButton.icon(
                        onPressed: _opening ? null : _handleOpenWith,
                        icon: _opening
                            ? const QuarkLoader(size: 18)
                            : const Icon(QuarkIcons.open_in_new),
                        label: const Text('Open with…'),
                      ),
                  ],
                ),
                if (_showPropertiesSection) ...[
                  SizedBox(height: tokens.spacingLg),
                  Container(
                    key: const ValueKey('generic_file_viewer_properties'),
                    width: double.infinity,
                    padding: EdgeInsets.all(tokens.spacingMd),
                    decoration: BoxDecoration(
                      color: tokens.card,
                      borderRadius: BorderRadius.circular(tokens.radiusLg),
                      border: Border.all(color: tokens.border),
                    ),
                    child: QuarkDocumentProperties(
                      properties: _properties,
                      isLoading: _isLoadingProperties,
                      error: _propertiesError == null
                          ? null
                          : Errors.message(
                              _propertiesError,
                              'load the properties',
                            ),
                      onRetry: _loadProperties,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
