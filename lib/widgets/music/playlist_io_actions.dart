import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/playlist_io.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Selected playlist file name and raw bytes returned by [pickPlaylistFile].
typedef PickedPlaylistFile = ({String name, Uint8List bytes});

/// Prompts the user to pick an M3U, M3U8, PLS, or XSPF file using
/// `file_picker` without `dart:io`, returning null if canceled (#3001).
Future<PickedPlaylistFile?> pickPlaylistFile() async {
  final files = await FilePicker.pickFiles(
    type: FileType.custom,
    allowedExtensions: const ['m3u8', 'm3u', 'pls', 'xspf'],
  );
  final file = files.firstOrNull;
  if (file == null) return null;
  final bytes = await file.readAsBytes();
  final name = file.name.trim().isEmpty ? 'playlist.m3u8' : file.name.trim();
  return (name: name, bytes: bytes);
}

/// Derives a default playlist display name from a picked [filename] by
/// stripping any folder prefix and playlist extension.
String defaultImportedPlaylistName(String filename) {
  final normalized = filename.replaceAll('\\', '/');
  final base = normalized.split('/').last.trim();
  final dot = base.lastIndexOf('.');
  final stem = dot > 0 ? base.substring(0, dot).trim() : base;
  return stem.isEmpty ? 'Imported Playlist' : stem;
}

/// Shows [PlaylistIoResultDialog] for [result], optionally navigating to the
/// newly created playlist when the user taps "Open playlist".
Future<void> showPlaylistIoResultDialog(
  BuildContext context, {
  required PlaylistImportResult result,
  VoidCallback? onOpenPlaylist,
}) => showDialog<void>(
  context: context,
  builder: (dialogContext) => PlaylistIoResultDialog(
    summary: result.toPackageSummary(),
    onOpenPlaylist: onOpenPlaylist == null
        ? null
        : () {
            Navigator.of(dialogContext).pop();
            onOpenPlaylist();
          },
    onClose: () => Navigator.of(dialogContext).pop(),
  ),
);
