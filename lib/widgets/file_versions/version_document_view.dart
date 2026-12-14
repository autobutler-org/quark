import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/document_viewer/document_viewer_image.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A saved version of a word-processing document (`.docx`, `.docm`, `.odt`,
/// `.rtf`) drawn read-only by [QuarkDocumentView] from the block stream the
/// Quark read out of that version (#4738).
///
/// Its pictures are fetched by [DocumentViewerImage] from the same version,
/// never from the file as it is now. Links are not followed: the version is
/// for reading, and the live document viewer is where a link opens.
class VersionDocumentView extends StatelessWidget {
  /// Draws [document], version [version] of the file at [filePath].
  const VersionDocumentView({
    required this.document,
    required this.filePath,
    required this.version,
    super.key,
  });

  /// The version as the Quark read it.
  final QuarkDocument document;

  /// The file's files-relative path on the internal drive.
  final String filePath;

  /// The version's id, which its pictures are read from.
  final String version;

  @override
  Widget build(BuildContext context) => QuarkDocumentView(
    document: document,
    imageBuilder: (context, image) =>
        DocumentViewerImage(image: image, filePath: filePath, version: version),
  );
}
