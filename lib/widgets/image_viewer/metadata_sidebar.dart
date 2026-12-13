import 'package:material_ui/material_ui.dart';
import 'package:quark/models/photo_metadata.dart';
import 'package:quark/widgets/image_viewer/metadata_content.dart';

/// The photo viewer's metadata panel on desktop.
class MetadataSidebar extends StatelessWidget {
  final String name;

  /// The file's size in bytes when known, for a photo without metadata.
  final int? fileSize;

  final PhotoMetadata? metadata;
  final bool loading;
  final void Function(AlbumRef album) onAlbumTap;

  /// The photo's Caption section (#4176), placed first; null for a photo
  /// with no Quark path, or one with no caption the viewer may not edit.
  final Widget? caption;

  /// The photo's tags (#3567), placed after its albums; null for a photo
  /// with no Quark path, which cannot carry any.
  final Widget? tags;

  /// Opens the location editor (#4175); null for an account that cannot
  /// change the photo's location.
  final VoidCallback? onEditLocation;

  /// Opens the date editor (#4174); null leaves the Edit row out, for a
  /// photo the account can only read.
  final VoidCallback? onEditDate;

  const MetadataSidebar({
    super.key,
    required this.name,
    this.fileSize,
    required this.metadata,
    required this.loading,
    required this.onAlbumTap,
    this.caption,
    this.tags,
    this.onEditLocation,
    this.onEditDate,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      color: const Color(0xFF111111),
      child: ListView(
        padding: const EdgeInsets.symmetric(vertical: 12),
        children: _buildSections(context),
      ),
    );
  }

  List<Widget> _buildSections(BuildContext context) => MetadataContent.sections(
    context: context,
    name: name,
    fileSize: fileSize,
    metadata: metadata,
    loading: loading,
    onAlbumTap: onAlbumTap,
    caption: caption,
    tags: tags,
    onEditLocation: onEditLocation,
    onEditDate: onEditDate,
  );
}
