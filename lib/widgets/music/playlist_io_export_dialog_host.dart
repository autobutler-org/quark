import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:quark/models/playlist_io.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens [PlaylistIoExportDialogHost] for [playlistName], returning the saved
/// filename when an export completed or null when canceled.
Future<String?> showPlaylistIoExportDialog(
  BuildContext context, {
  required String playlistName,
  required Future<Uint8List> Function(PlaylistExportFormat format) onFetchBytes,
  List<PlaylistIoExportFormatOption> options = defaultPlaylistExportOptions,
  Future<String?> Function(Uint8List bytes, String fileName) onSaveBytes =
      FilesService.saveBytesToFile,
}) => showDialog<String>(
  context: context,
  builder: (dialogContext) => PlaylistIoExportDialogHost(
    playlistName: playlistName,
    options: options,
    onFetchBytes: onFetchBytes,
    onSaveBytes: onSaveBytes,
  ),
);

/// App host around [PlaylistIoExportDialog] that owns the selected format,
/// calls [onFetchBytes], saves the downloaded file with [onSaveBytes], and
/// renders errors through [Errors.playlistExport] (#3001).
class PlaylistIoExportDialogHost extends StatefulWidget {
  /// Creates an export dialog host for [playlistName].
  const PlaylistIoExportDialogHost({
    required this.playlistName,
    required this.onFetchBytes,
    this.options = defaultPlaylistExportOptions,
    this.onSaveBytes = FilesService.saveBytesToFile,
    super.key,
  });

  /// Display name of the playlist being exported.
  final String playlistName;

  /// Available export format choices shown in the dialog.
  final List<PlaylistIoExportFormatOption> options;

  /// Fetches the serialized playlist bytes for the chosen format.
  final Future<Uint8List> Function(PlaylistExportFormat format) onFetchBytes;

  /// Saves [bytes] to disk or triggers a browser download.
  final Future<String?> Function(Uint8List bytes, String fileName) onSaveBytes;

  @override
  State<PlaylistIoExportDialogHost> createState() =>
      _PlaylistIoExportDialogHostState();
}

class _PlaylistIoExportDialogHostState
    extends State<PlaylistIoExportDialogHost> {
  PlaylistExportFormat _format = PlaylistExportFormat.m3u8;
  bool _exporting = false;
  String? _error;

  Future<void> _export() async {
    setState(() {
      _exporting = true;
      _error = null;
    });
    try {
      final bytes = await widget.onFetchBytes(_format);
      final fileName = '${widget.playlistName}${_format.extension}';
      final saved = await widget.onSaveBytes(bytes, fileName);
      if (!mounted) return;
      Navigator.of(context).pop(saved == null ? null : fileName);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _exporting = false;
        _error = Errors.playlistExport(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PlaylistIoExportDialog(
      playlistName: widget.playlistName,
      selectedFormat: _format.id,
      options: widget.options,
      isExporting: _exporting,
      error: _error,
      onFormatChanged: (id) => setState(() {
        _format = PlaylistExportFormat.fromId(id);
        _error = null;
      }),
      onExport: _export,
      onCancel: () => Navigator.of(context).pop(),
    );
  }
}
