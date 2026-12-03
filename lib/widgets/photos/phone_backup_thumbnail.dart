import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The phone's own thumbnail of one photo or video in its library, for the
/// Phone backup screen's list of failures (#4166).
///
/// App-coupled: it asks [PhoneBackupController.thumbnail] for the picture,
/// once per [assetId]. While it loads, and when the phone has none, it shows
/// a picture glyph on a muted square.
///
/// Key: `phone_backup_thumbnail_<assetId>` on the picture once it loads.
class PhoneBackupThumbnail extends StatefulWidget {
  /// Creates the thumbnail of [assetId], read through [controller].
  const PhoneBackupThumbnail({
    required this.assetId,
    required this.controller,
    super.key,
  });

  /// The phone library's id for the asset.
  final String assetId;

  /// The controller that reads the phone's library.
  final PhoneBackupController controller;

  @override
  State<PhoneBackupThumbnail> createState() => PhoneBackupThumbnailState();
}

/// The state of [PhoneBackupThumbnail]: the one request for its picture.
class PhoneBackupThumbnailState extends State<PhoneBackupThumbnail> {
  late Future<Uint8List?> _bytes = widget.controller.thumbnail(widget.assetId);

  @override
  void didUpdateWidget(PhoneBackupThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.assetId != widget.assetId ||
        oldWidget.controller != widget.controller) {
      _bytes = widget.controller.thumbnail(widget.assetId);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final placeholder = ColoredBox(
      color: tokens.border,
      child: Icon(
        QuarkIcons.image_outlined,
        size: 20,
        color: tokens.mutedForeground,
      ),
    );
    return FutureBuilder<Uint8List?>(
      future: _bytes,
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        if (snapshot.connectionState == ConnectionState.done &&
            bytes != null &&
            bytes.isNotEmpty) {
          return Image.memory(
            bytes,
            key: ValueKey('phone_backup_thumbnail_${widget.assetId}'),
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => placeholder,
          );
        }
        return placeholder;
      },
    );
  }
}
